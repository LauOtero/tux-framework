"""Tensores tipados para inferencia y primitivas tensoriales (compartido).

`Tensor` es un descriptor copiable por valor (forma de hasta `MAX_TENSOR_RANK`
dimensiones, tipo, nombre lógico y vista de memoria) apto para `Span[Tensor]` y
`List[Tensor]` sin asignación dinámica. Las salidas de inferencia residen en la
arena interna de `MaxModel` y son válidas hasta la siguiente inferencia o la
destrucción del modelo.
"""

from std.collections import Array
from std.origin import MutUntrackedOrigin
from std.memory import MutPointer

from contracts.errors import HalError, HalErrorKind


comptime MAX_TENSOR_RANK = 8
"""Rango máximo soportado por `Tensor`."""

comptime MAX_MODEL_OUTPUTS = 8
"""Número máximo de salidas extraídas de un modelo."""

comptime TENSOR_NAME_BYTES = 32
"""Capacidad en bytes del nombre lógico embebido en `Tensor`."""


enum TensorDType(Equatable, ImplicitlyCopyable, Writable):
    """Tipos de elemento soportados por el motor de inferencia."""

    case float32
    case float16
    case bfloat16
    case float8_e4m3fn
    case float8_e5m2
    case float4_e2m1fn
    case int8
    case uint8
    case int32
    case int64

    @inline(.always)
    def max_code(self) -> Int32:
        """Código `M_Dtype` de la API C de MAX (incluye bits de categoría)."""
        match self:
            case .float32:
                return Int32(17 | 64)
            case .float16:
                return Int32(15 | 64)
            case .bfloat16:
                return Int32(16 | 64)
            case .float8_e4m3fn:
                return Int32(11 | 64)
            case .float8_e5m2:
                return Int32(13 | 64)
            case .float4_e2m1fn:
                return Int32(0 | 64)
            case .int8:
                return Int32((3 << 1) | 128 | 1)
            case .uint8:
                return Int32((3 << 1) | 128)
            case .int32:
                return Int32((5 << 1) | 128 | 1)
            case .int64:
                return Int32((6 << 1) | 128 | 1)

    @inline(.always)
    def size_bits(self) -> Int:
        """Ancho en bits de un elemento (4 bits para FP4 empaquetado)."""
        match self:
            case .float32:
                return 32
            case .float16:
                return 16
            case .bfloat16:
                return 16
            case .float8_e4m3fn:
                return 8
            case .float8_e5m2:
                return 8
            case .float4_e2m1fn:
                return 4
            case .int8:
                return 8
            case .uint8:
                return 8
            case .int32:
                return 32
            case .int64:
                return 64

    @staticmethod
    def from_max_code(code: Int32) raises HalError -> TensorDType:
        """Convierte un `M_Dtype` de MAX a `TensorDType`."""
        if code == Int32(17 | 64):
            return TensorDType.float32
        if code == Int32(15 | 64):
            return TensorDType.float16
        if code == Int32(16 | 64):
            return TensorDType.bfloat16
        if code == Int32(11 | 64):
            return TensorDType.float8_e4m3fn
        if code == Int32(13 | 64):
            return TensorDType.float8_e5m2
        if code == Int32(0 | 64):
            return TensorDType.float4_e2m1fn
        if code == Int32((3 << 1) | 128 | 1):
            return TensorDType.int8
        if code == Int32((3 << 1) | 128):
            return TensorDType.uint8
        if code == Int32((5 << 1) | 128 | 1):
            return TensorDType.int32
        if code == Int32((6 << 1) | 128 | 1):
            return TensorDType.int64
        raise HalError(
            kind=HalErrorKind.not_supported,
            detail="tipo de tensor MAX no soportado: " + String(Int(code)),
            device=-1,
        )


enum QuantFormat(Equatable, ImplicitlyCopyable, Writable):
    """Formato de cuantización detectado en un artefacto AOT."""

    case none
    case nvfp4
    case mxfp4
    case mxfp8


def _encode_name(name: String) -> SIMD[DType.uint8, TENSOR_NAME_BYTES]:
    var out = SIMD[DType.uint8, TENSOR_NAME_BYTES](0)
    var tmp = name.copy()
    var bytes = tmp.as_bytes()
    var n = len(bytes)
    if n > TENSOR_NAME_BYTES - 1:
        n = TENSOR_NAME_BYTES - 1
    for i in range(n):
        out[i] = UInt8(bytes[i])
    return out


def _flatten_shape(shape: Array[Int64, MAX_TENSOR_RANK], rank: Int) raises HalError -> Tuple[SIMD[DType.int64, MAX_TENSOR_RANK], Int]:
    var sh = SIMD[DType.int64, MAX_TENSOR_RANK](0)
    var numel = 1
    for i in range(rank):
        var d = shape[i]
        guard d >= 0 else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="dimensión negativa en tensor",
                device=-1,
            )
        sh[i] = d
        numel *= Int(d)
    return (sh, numel)


@fieldwise_init
struct Tensor(Copyable, Movable, ImplicitlyCopyable):
    """Descriptor de tensor: tipo, forma, vista de datos y nombre lógico."""

    var dtype: TensorDType
    var _shape: SIMD[DType.int64, MAX_TENSOR_RANK]
    var _rank: Int
    var _data: MutPointer[UInt8, MutUntrackedOrigin]
    var _numel: Int
    var _name: SIMD[DType.uint8, TENSOR_NAME_BYTES]

    @staticmethod
    def wrap(
        data: MutPointer[UInt8, _],
        dtype: TensorDType,
        shape: Array[Int64, MAX_TENSOR_RANK],
        rank: Int,
        name: String = "",
    ) raises HalError -> Tensor:
        """Crea una vista no propietaria validando rango y dimensiones."""
        guard rank >= 0 and rank <= MAX_TENSOR_RANK else:
            raise HalError(
                kind=HalErrorKind.invalid_argument,
                detail="rango de tensor fuera de [0, 8]",
                device=-1,
            )
        var sh_numel = _flatten_shape(shape, rank)
        var p = data.unsafe_origin_cast[MutUntrackedOrigin]()
        return Tensor(
            dtype,
            sh_numel[0],
            rank,
            p,
            sh_numel[1],
            _encode_name(name),
        )

    @staticmethod
    def wrap_f32(
        data: MutPointer[Float32, _],
        len: Int,
        name: String = "",
    ) raises HalError -> Tensor:
        """Vista 1-D Float32 sobre memoria del usuario."""
        var shape = Array[Int64, MAX_TENSOR_RANK](fill=Int64(0))
        shape[0] = Int64(len)
        var p = data.unsafe_origin_cast[MutUntrackedOrigin]()
        return Tensor.wrap(
            p.unsafe_bitcast[UInt8](),
            TensorDType.float32,
            shape,
            1,
            name,
        )

    @staticmethod
    def from_descriptor(
        dtype: TensorDType,
        shape: SIMD[DType.int64, MAX_TENSOR_RANK],
        rank: Int,
        data: MutPointer[UInt8, MutUntrackedOrigin],
        numel: Int,
        name: String,
    ) -> Tensor:
        """Construye un descriptor desde metadatos ya validados."""
        return Tensor(dtype, shape, rank, data, numel, _encode_name(name))

    @inline(.always)
    def data_ptr(self) -> MutPointer[UInt8, MutUntrackedOrigin]:
        return self._data

    @inline(.always)
    def rank(self) -> Int:
        return self._rank

    @inline(.always)
    def numel(self) -> Int:
        return self._numel

    @inline(.always)
    def dim(self, axis: Int) -> Int64:
        return self._shape[axis]

    def name(self) -> String:
        var out = String()
        for i in range(TENSOR_NAME_BYTES):
            var c = UInt8(self._name[i])
            if c == 0:
                break
            out += chr(Int(c))
        return out

    def shape_copy(self) -> Array[Int64, MAX_TENSOR_RANK]:
        var out = Array[Int64, MAX_TENSOR_RANK](fill=Int64(0))
        for i in range(self._rank):
            out[i] = self._shape[i]
        return out

    def size_bytes(self) -> Int:
        return (self._numel * self.dtype.size_bits() + 7) // 8
