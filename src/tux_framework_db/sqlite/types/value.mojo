"""Valor tipado de una celda o parámetro SQLite (union de 1.3)."""

from .codes import StorageClass


union Value(Copyable, Movable, Writable):
    """Almacena una celda SQLite con su clase de almacenamiento nativa.

    Casos:
        null: Valor SQL NULL.
        integer: Entero de 64 bits (``SQLITE_INTEGER``).
        real: Real de 64 bits (``SQLITE_FLOAT``).
        text: Texto UTF-8 poseído (``SQLITE_TEXT``).
        blob: Bytes poseídos (``SQLITE_BLOB``).
    """

    case null()
    case integer(Int64)
    case real(Float64)
    case text(String)
    case blob(List[UInt8])

    def storage_class(self) -> StorageClass:
        """Devuelve la clase de almacenamiento SQLite del valor.

        Returns:
            ``StorageClass`` correspondiente al caso activo.
        """
        match self:
            case .null():
                return StorageClass.null
            case .integer(_):
                return StorageClass.integer
            case .real(_):
                return StorageClass.float
            case .text(_):
                return StorageClass.text
            case .blob(_):
                return StorageClass.blob

    def write_to(self, mut writer: Some[Writer]) -> None:
        """Escribe el valor en forma legible.

        Args:
            writer: Gestor de salida de texto destino.
        """
        match self:
            case .null():
                writer.write("NULL")
            case .integer(v):
                writer.write(v)
            case .real(v):
                writer.write(v)
            case .text(v):
                writer.write(v)
            case .blob(v):
                writer.write("<blob ", len(v), " bytes>")
