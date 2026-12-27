"""Errores tipados y semántica de degradación de tux_framework."""


enum HalErrorKind(Writable):
    case not_found
    case not_supported
    case out_of_memory
    case invalid_argument
    case device_fault
    case kat_failed
    case wcet_exceeded
    case timeout
    case plugin_load_failed


@fieldwise_init
struct HalError(Copyable, Writable):
    """Error estructurado del framework.

    Cualquier tipo puede ser usado como error en Mojo 1.3; se conforma a
    `Writable` para producir un mensaje legible al propagarse.
    """

    var kind: HalErrorKind
    var detail: String
    var device: Int32

    def write_to(self, mut writer: Some[Writer]):
        writer.write("HalError(", self.kind, ": ", self.detail, ")")
