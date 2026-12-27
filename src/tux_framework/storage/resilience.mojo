"""Almacenamiento resiliente portable Linux/macOS (`tux_framework.storage`).

Aporta primitivas genéricas reutilizables por cualquier consumidor:

- `record_crc`: CRC-32C de `secuencia || payload` (detecta reordenación).
- `WalWriter` y `wal_replay_count`: WAL append-only con cabecera
  `[u32 len][u32 crc][u64 seq]`, `fsync` por lotes y reproducción que se
  detiene en la primera entrada corrupta.
- `golden_save` / `golden_load` / `golden_crc`: imagen golden atómica
  (`tmp` + `fsync` + `rename`) con trailer `[u32 len][u32 crc]`.

Sin asignación dinámica: los buffers son fijos o del llamador. Las banderas de
`open` se seleccionan en tiempo de compilación para Linux y macOS.
"""

from std.collections import Array
from std.ffi import c_int, c_size_t, external_call
from std.memory import ImmPointer, MutPointer
from std.sys.info import CompilationTarget

from contracts.errors import HalError, HalErrorKind
from tux_framework.crc.catalog import CrcAlgorithm, crc_compute_alg, crc_params
from tux_framework.crc.engine import crc32_combine
from tux_framework.wire.pdu_codec import (
    read_u32_le,
    write_u32_le,
    write_u64_le,
)

comptime WAL_HDR_BYTES: Int = 16
comptime WAL_REC_MAX: Int = 1_048_576
comptime GOLDEN_TRAILER_BYTES: Int = 8
comptime _SEEK_END: Int32 = 2
comptime _SEEK_SET: Int32 = 0


def _open_write_flags() -> Int32:
    comptime if CompilationTarget.is_macos():
        return Int32(1 | 0x200 | 0x400 | 0x1000000)
    else:
        return Int32(1 | 0x40 | 0x200 | 0x80000)


def _open_append_flags() -> Int32:
    comptime if CompilationTarget.is_macos():
        return Int32(1 | 0x200 | 0x8 | 0x1000000)
    else:
        return Int32(1 | 0x40 | 0x400 | 0x80000)


def _crc32c_two_segments(
    head: ImmPointer[UInt8, _],
    head_len: Int,
    payload: ImmPointer[UInt8, _],
    payload_len: Int,
) -> UInt32:
    var hc = UInt32(
        crc_compute_alg(CrcAlgorithm.crc_32_iscsi, head, head_len)
    )
    if payload_len <= 0:
        return hc
    var pc = UInt32(
        crc_compute_alg(CrcAlgorithm.crc_32_iscsi, payload, payload_len)
    )
    return UInt32(
        crc32_combine(
            crc_params(CrcAlgorithm.crc_32_iscsi), hc, pc, payload_len
        )
    )


def record_crc(
    seq: UInt64, payload: ImmPointer[UInt8, _], payload_len: Int
) -> UInt32:
    """CRC-32C sobre la secuencia little-endian seguida del payload."""
    var seq_bytes = Array[UInt8, 8](fill=UInt8(0))
    write_u64_le(seq_bytes.unsafe_ptr(), 0, seq)
    return _crc32c_two_segments(
        seq_bytes.unsafe_ptr(), 8, payload, payload_len
    )


def golden_crc(data: ImmPointer[UInt8, _], length: Int) -> UInt32:
    """CRC-32C usado en las imágenes golden."""
    return UInt32(
        crc_compute_alg(CrcAlgorithm.crc_32_iscsi, data, length)
    )


def _write_all(
    fd: Int32, data: ImmPointer[UInt8, _], length: Int
) raises HalError:
    var written = 0
    while written < length:
        var chunk = external_call["write", Int64](
            c_int(fd),
            data.unsafe_offset(written),
            c_size_t(length - written),
        )
        if chunk <= 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="escritura falló en almacenamiento",
                device=-1,
            )
        written += Int(chunk)


def _read_exact(
    fd: Int32, dst: MutPointer[UInt8, _], length: Int
) -> Bool:
    var read = 0
    while read < length:
        var chunk = external_call["read", Int64](
            c_int(fd),
            dst.unsafe_offset(read),
            c_size_t(length - read),
        )
        if chunk <= 0:
            return False
        read += Int(chunk)
    return True


struct WalWriter(Movable):
    """Escritor de WAL append-only con `fsync` por lotes."""

    var fd: Int32
    var pending: UInt32
    var batch: UInt32
    var seq: UInt64
    var opened: Bool

    def __init__(out self):
        self.fd = Int32(-1)
        self.pending = UInt32(0)
        self.batch = UInt32(1)
        self.seq = UInt64(0)
        self.opened = False

    def open(mut self, path: String, batch: UInt32 = 1) raises HalError:
        """Abre (o crea) el WAL en modo append."""
        if self.opened:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="WAL ya abierto",
                device=-1,
            )
        var owned = String(path)
        var fd = external_call["open", c_int, num_fixed_args=3](
            owned.as_c_string_span(),
            c_int(_open_append_flags()),
            c_int(420),
        )
        if fd < 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="no se pudo abrir el WAL",
                device=-1,
            )
        self.fd = Int32(fd)
        self.batch = batch if batch > UInt32(0) else UInt32(1)
        self.pending = UInt32(0)
        self.seq = UInt64(0)
        self.opened = True

    def append(
        mut self, rec: ImmPointer[UInt8, _], length: Int
    ) raises HalError:
        """Añade un registro y fuerza `fsync` si se alcanza el lote."""
        if not self.opened:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="WAL no abierto",
                device=-1,
            )
        if length < 0 or length > WAL_REC_MAX:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="registro WAL fuera de rango",
                device=-1,
            )
        var header = Array[UInt8, WAL_HDR_BYTES](fill=UInt8(0))
        write_u32_le(header.unsafe_ptr(), 0, UInt32(length))
        write_u32_le(header.unsafe_ptr(), 4, record_crc(self.seq, rec, length))
        write_u64_le(header.unsafe_ptr(), 8, self.seq)
        _write_all(self.fd, header.unsafe_ptr(), WAL_HDR_BYTES)
        if length > 0:
            _write_all(self.fd, rec, length)
        self.seq += UInt64(1)
        self.pending += UInt32(1)
        if self.pending >= self.batch:
            self.sync()

    def sync(mut self) raises HalError:
        """Fuerza `fsync` del descriptor y limpia el contador pendiente."""
        if not self.opened:
            return
        var rc = external_call["fsync", c_int](c_int(self.fd))
        if rc != 0:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="fsync del WAL falló",
                device=-1,
            )
        self.pending = UInt32(0)

    def sequence(self) -> UInt64:
        """Número de secuencia del siguiente registro."""
        return self.seq

    def close(mut self):
        """Sincroniza best-effort y cierra el descriptor."""
        if not self.opened:
            return
        try:
            self.sync()
        except:
            pass
        _ = external_call["close", c_int](c_int(self.fd))
        self.fd = Int32(-1)
        self.opened = False


def wal_replay_count(
    path: String,
    scratch: MutPointer[UInt8, _],
    scratch_cap: Int,
) raises HalError -> Int:
    """Cuenta entradas WAL válidas usando `scratch` como buffer de lectura.

    Se detiene en la primera entrada truncada, corrupta o demasiado grande.
    Devuelve 0 si el fichero no existe.
    """
    var owned = String(path)
    var fd = external_call["open", c_int, num_fixed_args=3](
        owned.as_c_string_span(), c_int(0), c_int(0)
    )
    if fd < 0:
        return 0
    var count = 0
    var header = Array[UInt8, WAL_HDR_BYTES](fill=UInt8(0))
    var keep_going = True
    while keep_going:
        if not _read_exact(Int32(fd), header.unsafe_ptr(), WAL_HDR_BYTES):
            break
        var length = Int(read_u32_le(header.unsafe_ptr(), 0))
        var crc = read_u32_le(header.unsafe_ptr(), 4)
        var seq = UInt64(0)
        # Leer secuencia (LE de 8 bytes en offsets 8..15).
        for i in range(8):
            seq |= UInt64(header[8 + i]) << UInt64(8 * i)
        if length < 0 or length > WAL_REC_MAX or length > scratch_cap:
            break
        if length > 0:
            if not _read_exact(Int32(fd), scratch, length):
                break
        if record_crc(seq, scratch.as_imm(), length) != crc:
            break
        count += 1
    _ = external_call["close", c_int](fd)
    return count


def golden_save(
    path: String, data: ImmPointer[UInt8, _], length: Int
) raises HalError:
    """Guarda una imagen golden atómica (`tmp` + `fsync` + `rename`)."""
    if length < 0:
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="tamaño golden negativo",
            device=-1,
        )
    var tmp = String(path) + String(".tmp")
    var target = String(path)
    var fd = external_call["open", c_int, num_fixed_args=3](
        tmp.as_c_string_span(), c_int(_open_write_flags()), c_int(420)
    )
    if fd < 0:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="no se pudo crear la imagen golden temporal",
            device=-1,
        )
    if length > 0:
        try:
            _write_all(Int32(fd), data, length)
        except:
            _ = external_call["close", c_int](fd)
            raise
    var trailer = Array[UInt8, GOLDEN_TRAILER_BYTES](fill=UInt8(0))
    write_u32_le(trailer.unsafe_ptr(), 0, UInt32(length))
    write_u32_le(trailer.unsafe_ptr(), 4, golden_crc(data, length))
    try:
        _write_all(Int32(fd), trailer.unsafe_ptr(), GOLDEN_TRAILER_BYTES)
    except:
        _ = external_call["close", c_int](fd)
        raise
    var sync_rc = external_call["fsync", c_int](fd)
    _ = external_call["close", c_int](fd)
    if sync_rc != 0:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="fsync de la imagen golden falló",
            device=-1,
        )
    var rc = external_call["rename", c_int](
        tmp.as_c_string_span(), target.as_c_string_span()
    )
    if rc != 0:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="rename de la imagen golden falló",
            device=-1,
        )


def golden_load(
    path: String, dst: MutPointer[UInt8, _], cap: Int
) raises HalError -> Int:
    """Carga y verifica una imagen golden; devuelve su longitud."""
    var owned = String(path)
    var fd = external_call["open", c_int, num_fixed_args=3](
        owned.as_c_string_span(), c_int(0), c_int(0)
    )
    if fd < 0:
        raise HalError(
            kind=HalErrorKind.not_found,
            detail="imagen golden no encontrada",
            device=-1,
        )
    var size = external_call["lseek", Int64](
        c_int(fd), Int64(0), c_int(_SEEK_END)
    )
    if size < Int64(GOLDEN_TRAILER_BYTES):
        _ = external_call["close", c_int](fd)
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="imagen golden demasiado corta",
            device=-1,
        )
    var payload_len = Int(size) - GOLDEN_TRAILER_BYTES
    if payload_len > cap:
        _ = external_call["close", c_int](fd)
        raise HalError(
            kind=HalErrorKind.invalid_argument,
            detail="buffer insuficiente para la imagen golden",
            device=-1,
        )
    var pos = external_call["lseek", Int64](
        c_int(fd), Int64(0), c_int(_SEEK_SET)
    )
    if pos != Int64(0):
        _ = external_call["close", c_int](fd)
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="lseek de la imagen golden falló",
            device=-1,
        )
    if payload_len > 0:
        if not _read_exact(Int32(fd), dst, payload_len):
            _ = external_call["close", c_int](fd)
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="lectura incompleta de la imagen golden",
                device=-1,
            )
    var trailer = Array[UInt8, GOLDEN_TRAILER_BYTES](fill=UInt8(0))
    if not _read_exact(Int32(fd), trailer.unsafe_ptr(), GOLDEN_TRAILER_BYTES):
        _ = external_call["close", c_int](fd)
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="trailer de la imagen golden truncado",
            device=-1,
        )
    _ = external_call["close", c_int](fd)
    var expected_len = read_u32_le(trailer.unsafe_ptr(), 0)
    var expected_crc = read_u32_le(trailer.unsafe_ptr(), 4)
    if expected_len != UInt32(payload_len):
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="longitud de la imagen golden inconsistente",
            device=-1,
        )
    if golden_crc(dst.as_imm(), payload_len) != expected_crc:
        raise HalError(
            kind=HalErrorKind.device_fault,
            detail="CRC de la imagen golden inválido",
            device=-1,
        )
    return payload_len
