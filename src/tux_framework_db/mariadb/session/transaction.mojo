"""Transacciones MariaDB/MySQL con rollback automático al destruir el guard.

``Transaction`` se crea con ``Connection.begin()``. Emite ``START TRANSACTION``
y, si no se llama a ``commit()`` antes de que el valor se destruya, su
destructor emite ``ROLLBACK``. No existe ningún commit implícito.
"""

from std.memory import ArcPointer

from ..core._exec import _ConnCell, exec_text, run
from ..types.errors import MysqlError
from ..query.params import Params
from ..query.result import Result


def _is_valid_identifier(name: StringSpan) -> Bool:
    """Valida un nombre de savepoint (``[A-Za-z0-9_]+``)."""
    if name.byte_length() == 0:
        return False
    for b in name.as_bytes():
        var alpha = (b >= UInt8(65) and b <= UInt8(90)) or (
            b >= UInt8(97) and b <= UInt8(122)
        )
        var digit = b >= UInt8(48) and b <= UInt8(57)
        if not (alpha or digit or b == UInt8(95)):
            return False
    return True


struct Transaction(Movable):
    """Guard RAII de una transacción MariaDB/MySQL."""

    var _cell: ArcPointer[_ConnCell]
    var _active: Bool

    def __init__(out self, cell: ArcPointer[_ConnCell]) raises MysqlError:
        """Inicia la transacción con ``START TRANSACTION``.

        Args:
            cell: Celda compartida de la conexión.

        Raises:
            MysqlError: Si la conexión está cerrada o ``START TRANSACTION``
                falla.
        """
        self._cell = cell
        self._active = False
        exec_text(cell, "START TRANSACTION")
        self._active = True

    def __deinit__(deinit self):
        """Revierte la transacción si sigue activa al destruirse."""
        if self._active and self._cell[].ptr != 0:
            try:
                exec_text(self._cell, "ROLLBACK")
            except:
                pass

    def _ensure_active(self) raises MysqlError:
        """Comprueba que la transacción siga activa."""
        if not self._active:
            raise MysqlError(
                sqlstate=String("25000"),
                message="mariadb: la transacción no está activa",
            )

    def is_active(self) -> Bool:
        """Indica si la transacción sigue abierta."""
        return self._active

    def commit(mut self) raises MysqlError:
        """Confirma la transacción con ``COMMIT``."""
        self._ensure_active()
        exec_text(self._cell, "COMMIT")
        self._active = False

    def rollback(mut self) raises MysqlError:
        """Revierte la transacción con ``ROLLBACK``."""
        self._ensure_active()
        exec_text(self._cell, "ROLLBACK")
        self._active = False

    def savepoint(mut self, name: StringSpan) raises MysqlError:
        """Crea un savepoint dentro de la transacción."""
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: nombre de savepoint inválido: "
                + String(name),
            )
        exec_text(self._cell, "SAVEPOINT " + String(name))

    def rollback_to(mut self, name: StringSpan) raises MysqlError:
        """Revierte hasta el savepoint ``name``."""
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: nombre de savepoint inválido: "
                + String(name),
            )
        exec_text(self._cell, "ROLLBACK TO SAVEPOINT " + String(name))

    def release(mut self, name: StringSpan) raises MysqlError:
        """Libera el savepoint ``name``."""
        self._ensure_active()
        if not _is_valid_identifier(name):
            raise MysqlError(
                sqlstate=String("HY000"),
                message="mariadb: nombre de savepoint inválido: "
                + String(name),
            )
        exec_text(self._cell, "RELEASE SAVEPOINT " + String(name))

    def execute(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises MysqlError -> Int64:
        """Ejecuta una sentencia dentro de la transacción.

        Returns:
            Filas afectadas.
        """
        self._ensure_active()
        return run(self._cell, String(sql), params, False).rows_affected()

    def query(
        mut self, sql: StringSpan, params: Params = Params()
    ) raises MysqlError -> Result:
        """Ejecuta una consulta dentro de la transacción y devuelve filas."""
        self._ensure_active()
        return run(self._cell, String(sql), params, True)
