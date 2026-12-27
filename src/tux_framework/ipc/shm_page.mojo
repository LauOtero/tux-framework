"""Página de memoria compartida mapeada por fichero (`tux_framework.ipc`).

`ShmPage` crea (dueño) o abre en solo lectura (lector) un fichero de tamaño
fijo en `/dev/shm` y lo mapea con `mmap` `MAP_SHARED`, sin asignación dinámica.
El creador escribe el tamaño con `ftruncate` y, al cerrar, desmapea, cierra el
descriptor y elimina el nodo si es dueño. En macOS (donde no hay `/dev/shm`
estándar) el objeto degrada a inactivo sin abortar.
"""

from std.ffi import c_int, c_size_t, external_call
from std.memory import MutPointer
from std.origin import MutUntrackedOrigin
from std.sys.info import CompilationTarget

comptime SHM_DEFAULT_MODE: Int = 438
"""Modo por defecto del fichero SHM (`0666`)."""

comptime _O_RDONLY: Int32 = 0
comptime _O_RDWR: Int32 = 2
comptime _O_CREAT: Int32 = 64
comptime _PROT_READ: Int32 = 1
comptime _PROT_WRITE: Int32 = 2
comptime _MAP_SHARED: Int32 = 1


@fieldwise_init
struct ShmPage(Movable):
    """Mapeo de una página SHM de tamaño fijo (escritor dueño o lector)."""

    var addr: Int64
    var size: Int
    var fd: Int32
    var active: Bool
    var owner: Bool
    var path: String

    @staticmethod
    def _inactive() -> ShmPage:
        """Valor inactivo común para fallos o plataformas sin `/dev/shm`."""
        return ShmPage(
            addr=Int64(-1),
            size=0,
            fd=Int32(-1),
            active=False,
            owner=False,
            path=String(""),
        )

    @staticmethod
    def create(
        path: String, size: Int, mode: Int = SHM_DEFAULT_MODE
    ) -> ShmPage:
        """Crea/abre la página con permisos de escritura y la mapea."""
        comptime if not CompilationTarget.is_linux():
            return ShmPage._inactive()
        else:
            if size <= 0:
                return ShmPage._inactive()
            var owned = String(path)
            var open_mode = UInt32(mode)
            var fd = Int32(
                external_call["open", c_int, num_fixed_args=2](
                    owned.as_c_string_span(),
                    c_int(_O_RDWR | _O_CREAT),
                    open_mode,
                )
            )
            if fd < 0:
                return ShmPage._inactive()
            var tr = external_call["ftruncate", c_int](c_int(fd), Int64(size))
            if tr != 0:
                _ = external_call["close", c_int](c_int(fd))
                return ShmPage._inactive()
            var addr = external_call["mmap", Int64](
                UInt64(0),
                c_size_t(size),
                c_int(_PROT_READ | _PROT_WRITE),
                c_int(_MAP_SHARED),
                c_int(fd),
                Int64(0),
            )
            if addr == Int64(-1) or addr == Int64(0):
                _ = external_call["close", c_int](c_int(fd))
                return ShmPage._inactive()
            return ShmPage(
                addr=addr,
                size=size,
                fd=fd,
                active=True,
                owner=True,
                path=owned^,
            )

    @staticmethod
    def open_reader(path: String, size: Int) -> ShmPage:
        """Abre la página existente en solo lectura y la mapea."""
        comptime if not CompilationTarget.is_linux():
            return ShmPage._inactive()
        else:
            if size <= 0:
                return ShmPage._inactive()
            var owned = String(path)
            var fd = Int32(
                external_call["open", c_int, num_fixed_args=2](
                    owned.as_c_string_span(), c_int(_O_RDONLY), UInt32(0)
                )
            )
            if fd < 0:
                return ShmPage._inactive()
            var addr = external_call["mmap", Int64](
                UInt64(0),
                c_size_t(size),
                c_int(_PROT_READ),
                c_int(_MAP_SHARED),
                c_int(fd),
                Int64(0),
            )
            if addr == Int64(-1) or addr == Int64(0):
                _ = external_call["close", c_int](c_int(fd))
                return ShmPage._inactive()
            return ShmPage(
                addr=addr,
                size=size,
                fd=fd,
                active=True,
                owner=False,
                path=owned^,
            )

    def ok(self) -> Bool:
        """True si la página está mapeada y es utilizable."""
        return self.active and self.addr != Int64(-1) and self.addr != Int64(0)

    def base(self) -> MutPointer[UInt8, MutUntrackedOrigin]:
        """Puntero base al inicio de la página mapeada."""
        return MutPointer[UInt8, MutUntrackedOrigin](
            unsafe_from_address=Int(self.addr)
        )

    def close(mut self):
        """Desmapea, cierra el descriptor y elimina el nodo si es dueño."""
        if self.ok():
            _ = external_call["munmap", c_int](
                UInt64(self.addr), c_size_t(self.size)
            )
        if self.fd >= 0:
            _ = external_call["close", c_int](c_int(self.fd))
            self.fd = Int32(-1)
        if self.owner and self.path.byte_length() > 0:
            var tmp = self.path.copy()
            _ = external_call["unlink", c_int](tmp.as_c_string_span())
        self.addr = Int64(-1)
        self.size = 0
        self.active = False
        self.owner = False
