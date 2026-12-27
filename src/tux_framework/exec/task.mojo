"""Tarea tipada con resultado diferido y error tipado."""

from contracts.errors import HalError, HalErrorKind


@fieldwise_init
struct Task[T: Copyable & Defaultable & Deinitable](Copyable, Movable):
    var _value: Self.T
    var _ready: Bool

    def ready(self) -> Bool:
        return self._ready

    def wait(mut self) raises HalError -> Self.T:
        guard self._ready else:
            raise HalError(
                kind=HalErrorKind.timeout,
                detail="tarea no completada",
                device=-1,
            )
        return self._value.copy()

    def cancel(mut self) -> Bool:
        guard self._ready else:
            self._ready = True
            return True
        return False

    @staticmethod
    def completed(value: Self.T) -> Self:
        return Self(value.copy(), True)

    @staticmethod
    def pending(value: Self.T) -> Self:
        return Self(value.copy(), False)
