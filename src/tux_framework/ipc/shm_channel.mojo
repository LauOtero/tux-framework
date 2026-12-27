"""Canal de memoria compartida SPSC.

Contrato binario alineado a línea de caché (64 B):

- `ShmHeader`: 64 B (magic de 32 bits, ring_mask, slot_stride,
  tsc_freq_hz, heartbeats atómicos y sync_mode).
- `ShmRingCtrl`: 128 B = 2 líneas: `head`/`cached_tail` en la línea del
  productor y `tail`/`cached_head`/`futex_seq`/`waiters` en la del consumidor.
- `ShmSlot`: 1600 B = 25 líneas: cabecera de 16 B + payload de 1536 B + pad 48 B.

El anillo es Single-Producer/Single-Consumer lock-free: los índices se acceden
con `Atomic.load/store` acquire/release sobre la región mapeada, sin
asignación dinámica ni syscalls en el camino caliente. Las referencias a una
ranura se confinan a `ShmTicket` (índice + offset) para no prolongar préstamos
sobre la región tras liberar el índice.
"""

from std.atomic import Atomic, Ordering
from std.collections.optional import Optional
from std.memory import ImmPointer, MutPointer
from std.origin import MutUntrackedOrigin

from contracts.errors import HalError, HalErrorKind

comptime SHM_MAGIC: UInt32 = 0x54555857
comptime SHM_ABI_VERSION: UInt32 = 0x000230
comptime SHM_HEADER_BYTES: Int = 64
comptime SHM_RING_CTRL_OFFSET: Int = 64
comptime SHM_RING_CTRL_BYTES: Int = 128
comptime SHM_SLOTS_OFFSET: Int = 192
comptime SHM_SLOT_BYTES: Int = 1600
comptime SHM_SLOT_HEADER_BYTES: Int = 16
comptime SHM_PAYLOAD_BYTES: Int = 1536

# Offsets absolutos dentro de la región mapeada.
comptime _HDR_MAGIC: Int = 0
comptime _HDR_VERSION: Int = 4
comptime _HDR_RING_MASK: Int = 8
comptime _HDR_SLOT_STRIDE: Int = 12
comptime _HDR_TSC_FREQ: Int = 16
comptime _HDR_DAEMON_HB: Int = 24
comptime _HDR_CLIENT_HB: Int = 32
comptime _HDR_SYNC_MODE: Int = 40

comptime _RC_HEAD: Int = SHM_RING_CTRL_OFFSET + 0
comptime _RC_CACHED_TAIL: Int = SHM_RING_CTRL_OFFSET + 8
comptime _RC_TAIL: Int = SHM_RING_CTRL_OFFSET + 64
comptime _RC_CACHED_HEAD: Int = SHM_RING_CTRL_OFFSET + 72
comptime _RC_FUTEX_SEQ: Int = SHM_RING_CTRL_OFFSET + 80
comptime _RC_WAITERS: Int = SHM_RING_CTRL_OFFSET + 84

comptime _SLOT_TS: Int = 0
comptime _SLOT_SEQ: Int = 8
comptime _SLOT_LEN: Int = 12
comptime _SLOT_PROTO: Int = 14
comptime _SLOT_CMD: Int = 15
comptime _SLOT_PAYLOAD: Int = SHM_SLOT_HEADER_BYTES


# ---------------------------------------------------------------------------
# Structs de contrato binario (verificados por tamaño en tests)
# ---------------------------------------------------------------------------
@fieldwise_init
@align(64)
struct ShmHeader(Copyable, Movable):
    """Cabecera SHM (64 B) — layout ABI v2.3."""

    var magic: UInt32
    var abi_version: UInt32
    var ring_mask: UInt32
    var slot_stride: UInt32
    var tsc_freq_hz: UInt64
    var daemon_hb: UInt64
    var client_hb: UInt64
    var sync_mode: UInt8
    var pad_u8: UInt8
    var pad_u16: UInt16
    var pad_u32: UInt32
    var pad_u64_a: UInt64
    var pad_u64_b: UInt64


@fieldwise_init
@align(64)
struct ShmRingCtrl(Copyable, Movable):
    """Control del anillo (128 B = 2 líneas de caché) — layout ABI v2.3."""

    var head: UInt64
    var cached_tail: UInt64
    var pad_prod_0: UInt64
    var pad_prod_1: UInt64
    var pad_prod_2: UInt64
    var pad_prod_3: UInt64
    var pad_prod_4: UInt64
    var pad_prod_5: UInt64
    var tail: UInt64
    var cached_head: UInt64
    var futex_seq: UInt32
    var waiters: UInt32
    var pad_cons_0: UInt64
    var pad_cons_1: UInt64
    var pad_cons_2: UInt64
    var pad_cons_3: UInt64
    var pad_cons_4: UInt64


@fieldwise_init
@align(64)
struct ShmSlot(Copyable, Movable):
    """Ranura SHM (1600 B = 25 líneas) — layout ABI v2.3."""

    var timestamp_tsc: UInt64
    var seq_num: UInt32
    var payload_len: UInt16
    var protocol: UInt8
    var priority_or_cmd: UInt8
    var payload: Array[UInt8, SHM_PAYLOAD_BYTES]
    var pad_0: UInt64
    var pad_1: UInt64
    var pad_2: UInt64
    var pad_3: UInt64
    var pad_4: UInt64
    var pad_5: UInt64


def shm_header_new(
    ring_mask: UInt32, tsc_freq_hz: UInt64 = 0
) -> ShmHeader:
    """Construye una cabecera SHM válida para `ring_mask`."""
    return ShmHeader(
        magic=SHM_MAGIC,
        abi_version=SHM_ABI_VERSION,
        ring_mask=ring_mask,
        slot_stride=UInt32(SHM_SLOT_BYTES),
        tsc_freq_hz=tsc_freq_hz,
        daemon_hb=0,
        client_hb=0,
        sync_mode=0,
        pad_u8=0,
        pad_u16=0,
        pad_u32=0,
        pad_u64_a=0,
        pad_u64_b=0,
    )


# ---------------------------------------------------------------------------
# Acceso a campos en la región mapeada
# ---------------------------------------------------------------------------
@inline(.always)
def _load_u32(
    base: ImmPointer[UInt8, MutUntrackedOrigin], off: Int
) -> UInt32:
    return (
        base.unsafe_offset(off).unsafe_bitcast[UInt32]().unsafe_load(0)
    )


@inline(.always)
def _load_u64(
    base: ImmPointer[UInt8, MutUntrackedOrigin], off: Int
) -> UInt64:
    return (
        base.unsafe_offset(off).unsafe_bitcast[UInt64]().unsafe_load(0)
    )


@inline(.always)
def _store_u16(
    base: MutPointer[UInt8, MutUntrackedOrigin], off: Int, value: UInt16
):
    base.unsafe_offset(off).unsafe_bitcast[UInt16]().unsafe_store(0, value)


@inline(.always)
def _store_u32(
    base: MutPointer[UInt8, MutUntrackedOrigin], off: Int, value: UInt32
):
    base.unsafe_offset(off).unsafe_bitcast[UInt32]().unsafe_store(0, value)


@inline(.always)
def _store_u64(
    base: MutPointer[UInt8, MutUntrackedOrigin], off: Int, value: UInt64
):
    base.unsafe_offset(off).unsafe_bitcast[UInt64]().unsafe_store(0, value)


@fieldwise_init
struct ShmTicket(Copyable, Movable, ImplicitlyCopyable):
    """Reserva de una ranura del anillo: índice lógico y offset en la región."""

    var index: Int
    var slot_offset: Int


@fieldwise_init
struct ShmSlotMeta(Copyable, Movable, ImplicitlyCopyable):
    """Metadatos de cabecera de una ranura SHM."""

    var timestamp_tsc: UInt64
    var seq_num: UInt32
    var payload_len: UInt16
    var protocol: UInt8
    var priority_or_cmd: UInt8


struct ShmChannel(Copyable, Movable):
    """Vista del anillo SPSC sobre una región mapeada con ABI v2.3."""

    var base: MutPointer[UInt8, MutUntrackedOrigin]
    var ring_mask: UInt32

    def __init__(
        out self,
        base: MutPointer[UInt8, MutUntrackedOrigin],
        ring_mask: UInt32,
    ):
        self.base = base
        self.ring_mask = ring_mask

    @staticmethod
    def init_from_region(
        region: MutPointer[UInt8, _]
    ) raises HalError -> ShmChannel:
        """Valida la cabecera de la región mapeada y construye la vista."""
        var base = region.unsafe_origin_cast[MutUntrackedOrigin]()
        var imm = base.as_imm()
        guard _load_u32(imm, _HDR_MAGIC) == SHM_MAGIC else:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="magic SHM inválido",
                device=-1,
            )
        guard _load_u32(imm, _HDR_VERSION) >= SHM_ABI_VERSION else:
            raise HalError(
                kind=HalErrorKind.not_supported,
                detail="versión ABI SHM no soportada",
                device=-1,
            )
        guard _load_u32(imm, _HDR_SLOT_STRIDE) == UInt32(SHM_SLOT_BYTES) else:
            raise HalError(
                kind=HalErrorKind.device_fault,
                detail="slot_stride SHM inesperado",
                device=-1,
            )
        var mask = _load_u32(imm, _HDR_RING_MASK)
        guard (mask + UInt32(1)) & mask == 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="ring_mask SHM no es 2^n - 1",
                device=-1,
            )
        return ShmChannel(base, mask)

    def capacity(self) -> Int:
        return Int(self.ring_mask) + 1

    def _head_ptr(self) -> MutPointer[UInt64, MutUntrackedOrigin]:
        return self.base.unsafe_offset(_RC_HEAD).unsafe_bitcast[UInt64]()

    def _tail_ptr(self) -> MutPointer[UInt64, MutUntrackedOrigin]:
        return self.base.unsafe_offset(_RC_TAIL).unsafe_bitcast[UInt64]()

    def producer_index(self) -> UInt64:
        return Atomic.load[ordering=Ordering.acquire](self._head_ptr().as_imm())

    def consumer_index(self) -> UInt64:
        return Atomic.load[ordering=Ordering.acquire](self._tail_ptr().as_imm())

    # --- cabecera ABI: frecuencia, modo y heartbeats ---------------------
    def tsc_freq_hz(self) -> UInt64:
        """Frecuencia TSC calibrada publicada en la cabecera compartida."""
        return _load_u64(self.base.as_imm(), _HDR_TSC_FREQ)

    def slot_stride(self) -> UInt32:
        return _load_u32(self.base.as_imm(), _HDR_SLOT_STRIDE)

    def sync_mode(self) -> UInt8:
        return self.base.as_imm().unsafe_load(_HDR_SYNC_MODE)

    def read_daemon_hb(self) -> UInt64:
        """Último heartbeat TSC publicado por el extremo productor (relaxed)."""
        var p = self.base.unsafe_offset(_HDR_DAEMON_HB).unsafe_bitcast[UInt64]()
        return Atomic.load[ordering=Ordering.relaxed](p.as_imm())

    def write_client_hb(mut self, tsc: UInt64):
        """Publica el heartbeat TSC del cliente (relaxed, alineado 64 B)."""
        var p = self.base.unsafe_offset(_HDR_CLIENT_HB).unsafe_bitcast[UInt64]()
        Atomic.store[ordering=Ordering.relaxed](p, tsc)

    # --- productor -------------------------------------------------------
    def claim_slot(self) -> Optional[ShmTicket]:
        """Intenta reservar una ranura libre (productor, O(1))."""
        var head = self.producer_index()
        var tail = self.consumer_index()
        if head - tail >= UInt64(self.capacity()):
            return None
        var idx = Int(head & UInt64(self.ring_mask))
        return Optional[ShmTicket](
            ShmTicket(idx, SHM_SLOTS_OFFSET + idx * SHM_SLOT_BYTES)
        )

    def commit_slot(mut self) -> Bool:
        """Publica la ranura reclamada avanzando `head` con release."""
        var head_ptr = self._head_ptr()
        var head = Atomic.load[ordering=Ordering.relaxed](head_ptr.as_imm())
        Atomic.store[ordering=Ordering.release](head_ptr, head + UInt64(1))
        return True

    # --- consumidor ------------------------------------------------------
    def peek_slot(self) -> Optional[ShmTicket]:
        """Intenta obtener la siguiente ranura disponible (consumidor, O(1))."""
        var head = self.producer_index()
        var tail = self.consumer_index()
        if tail >= head:
            return None
        var idx = Int(tail & UInt64(self.ring_mask))
        return Optional[ShmTicket](
            ShmTicket(idx, SHM_SLOTS_OFFSET + idx * SHM_SLOT_BYTES)
        )

    def release_slot(mut self) -> Bool:
        """Libera la ranura consumida avanzando `tail` con release."""
        var tail_ptr = self._tail_ptr()
        var tail = Atomic.load[ordering=Ordering.relaxed](tail_ptr.as_imm())
        Atomic.store[ordering=Ordering.release](tail_ptr, tail + UInt64(1))
        return True

    # --- acceso a la ranura ---------------------------------------------
    def _slot_ptr(
        self, ticket: ShmTicket
    ) -> MutPointer[UInt8, MutUntrackedOrigin]:
        return self.base.unsafe_offset(ticket.slot_offset)

    def write_slot(
        self,
        ticket: ShmTicket,
        meta: ShmSlotMeta,
        payload: ImmPointer[UInt8, _],
    ) raises HalError:
        """Escribe la cabecera y el payload de una ranura reclamada."""
        guard Int(meta.payload_len) <= SHM_PAYLOAD_BYTES else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="payload_len SHM excede 1536",
                device=-1,
            )
        var sp = self._slot_ptr(ticket)
        _store_u64(sp, _SLOT_TS, meta.timestamp_tsc)
        _store_u32(sp, _SLOT_SEQ, meta.seq_num)
        _store_u16(sp, _SLOT_LEN, meta.payload_len)
        sp.unsafe_store(_SLOT_PROTO, meta.protocol)
        sp.unsafe_store(_SLOT_CMD, meta.priority_or_cmd)
        self._copy_payload_in(ticket, payload, Int(meta.payload_len))

    def _copy_payload_in(
        self, ticket: ShmTicket, payload: ImmPointer[UInt8, _], n: Int
    ):
        """Copia el payload a la ranura en bloques de 8 B (cola byte a byte)."""
        var dst = self._slot_ptr(ticket).unsafe_offset(_SLOT_PAYLOAD)
        var i = 0
        while i + 8 <= n:
            dst.unsafe_store[width=8, alignment=1](
                i, payload.unsafe_load[width=8, alignment=1](i)
            )
            i += 8
        while i < n:
            dst.unsafe_store(i, payload.unsafe_load(i))
            i += 1

    def copy_slot_payload(
        self, ticket: ShmTicket, dst: MutPointer[UInt8, _], n: Int
    ) raises HalError:
        """Copia `n` bytes del payload de la ranura al destino del llamador."""
        var meta = self.read_slot_meta(ticket)
        guard n >= 0 and n <= Int(meta.payload_len) else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="copia de payload fuera de límites",
                device=-1,
            )
        var src = self._slot_ptr(ticket).as_imm().unsafe_offset(_SLOT_PAYLOAD)
        var i = 0
        while i + 8 <= n:
            dst.unsafe_store[width=8, alignment=1](
                i, src.unsafe_load[width=8, alignment=1](i)
            )
            i += 8
        while i < n:
            dst.unsafe_store(i, src.unsafe_load(i))
            i += 1

    def read_slot_meta(self, ticket: ShmTicket) -> ShmSlotMeta:
        """Lee los metadatos de cabecera de una ranura."""
        var sp = self._slot_ptr(ticket).as_imm()
        return ShmSlotMeta(
            timestamp_tsc=sp.unsafe_offset(_SLOT_TS)
            .unsafe_bitcast[UInt64]()
            .unsafe_load(0),
            seq_num=sp.unsafe_offset(_SLOT_SEQ)
            .unsafe_bitcast[UInt32]()
            .unsafe_load(0),
            payload_len=sp.unsafe_offset(_SLOT_LEN)
            .unsafe_bitcast[UInt16]()
            .unsafe_load(0),
            protocol=sp.unsafe_load(_SLOT_PROTO),
            priority_or_cmd=sp.unsafe_load(_SLOT_CMD),
        )

    def slot_payload_ptr(
        self, ticket: ShmTicket
    ) -> MutPointer[UInt8, MutUntrackedOrigin]:
        """Puntero al inicio del payload de la ranura (1536 B)."""
        return self._slot_ptr(ticket).unsafe_offset(_SLOT_PAYLOAD)
