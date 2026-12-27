"""Pruebas AOT del motor de inferencia MAX (`facade.load_model` / `infer`).

Esta suite se compila y ejecuta con `mojo build` (no con `mojo run`) porque la
API C de MAX (`libmax`) y el JIT de Mojo registran opciones LLVM duplicadas en
el mismo proceso. Ver `scripts/run-tests.sh`.
"""

from std.collections import List, Span
from std.memory import MutPointer, unsafe_stack_allocation
from std.sys.info import has_accelerator
from std.testing import TestSuite, assert_almost_equal, assert_equal, assert_true

from facade import (
    MaxModel,
    detect_quantization,
    engine_status,
    inference_available,
    load_model,
)
from contracts.errors import HalError, HalErrorKind
from contracts.tensor import QuantFormat, Tensor, TensorDType


comptime CPU_MODEL = "tests/fixtures/model_add_cpu.mef"
comptime GPU_MODEL = "tests/fixtures/model_add_gpu.mef"
comptime FP8_MODEL = "tests/fixtures/model_fp8_ident.mef"


def _inputs_add(
    x1: MutPointer[Float32, _], x2: MutPointer[Float32, _]
) raises -> List[Tensor]:
    var inputs = List[Tensor]()
    inputs.append(Tensor.wrap_f32(x1, 8, "input0"))
    inputs.append(Tensor.wrap_f32(x2, 8, "input1"))
    return inputs^


def test_engine_status_and_availability() raises:
    assert_true(engine_status().startswith("max.engine:"))
    assert_equal(
        inference_available(), inference_available()
    )
    # En un binario AOT con MAX instalado el motor es utilizable.
    assert_true(inference_available())


def test_quantization_detection() raises:
    assert_true(detect_quantization(CPU_MODEL) == QuantFormat.none)
    assert_true(detect_quantization(FP8_MODEL) == QuantFormat.mxfp8)
    assert_true(detect_quantization("inexistente.mef") == QuantFormat.none)


def test_load_missing_model_raises_not_found() raises:
    var raised = False
    var kind = HalErrorKind.invalid_argument
    try:
        var model = load_model("tests/fixtures/no_existe.mef")
        _ = model.path
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.not_found)


def test_cpu_model_infer_add_and_repeat() raises:
    var model = load_model(CPU_MODEL)
    assert_true(model.quantization == QuantFormat.none)

    var x1 = unsafe_stack_allocation[8, Float32]()
    var x2 = unsafe_stack_allocation[8, Float32]()
    for i in range(8):
        x1.unsafe_store(i, Float32(Float64(i + 1)))
        x2.unsafe_store(i, Float32(Float64(8 - i)))
    var inputs = _inputs_add(x1, x2)

    var outputs = model.infer(Span(inputs))
    assert_equal(len(outputs), 1)
    assert_equal(outputs[0].numel(), 8)
    assert_equal(outputs[0].rank(), 1)
    assert_equal(outputs[0].dim(0), Int64(8))
    assert_true(outputs[0].dtype == TensorDType.float32)
    assert_true(outputs[0].name() == "output0")
    var out = outputs[0].data_ptr().unsafe_bitcast[Float32]()
    for i in range(8):
        assert_almost_equal(out.unsafe_load(i), 9.0)

    # Segunda inferencia (reaplica la arena de salida) con otros valores.
    for i in range(8):
        x1.unsafe_store(i, Float32(2.0))
        x2.unsafe_store(i, Float32(3.0))
    outputs = model.infer(Span(inputs))
    out = outputs[0].data_ptr().unsafe_bitcast[Float32]()
    for i in range(8):
        assert_almost_equal(out.unsafe_load(i), 5.0)
    # Mantiene vivo el modelo hasta haber copiado las salidas.
    assert_true(model.quantization == QuantFormat.none)


def test_infer_default_input_names() raises:
    var model = load_model(CPU_MODEL, False)
    assert_true(not model.accelerator_attached)
    var x1 = unsafe_stack_allocation[8, Float32]()
    var x2 = unsafe_stack_allocation[8, Float32]()
    for i in range(8):
        x1.unsafe_store(i, Float32(1.5))
        x2.unsafe_store(i, Float32(2.5))
    var inputs = List[Tensor]()
    inputs.append(Tensor.wrap_f32(x1, 8))  # nombre vacío -> "input0"
    inputs.append(Tensor.wrap_f32(x2, 8))  # nombre vacío -> "input1"
    var outputs = model.infer(Span(inputs))
    var out = outputs[0].data_ptr().unsafe_bitcast[Float32]()
    for i in range(8):
        assert_almost_equal(out.unsafe_load(i), 4.0)
    assert_true(not model.accelerator_attached)


def test_infer_validation_errors() raises:
    var model = load_model(CPU_MODEL, False)
    var empty = List[Tensor]()
    var raised = False
    var kind = HalErrorKind.device_fault
    try:
        var outputs = model.infer(Span(empty))
        _ = len(outputs)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.invalid_argument)

    # Faltan entradas: MAX rechaza la ejecución.
    var x1 = unsafe_stack_allocation[8, Float32]()
    var one = List[Tensor]()
    one.append(Tensor.wrap_f32(x1, 8, "input0"))
    raised = False
    kind = HalErrorKind.invalid_argument
    try:
        var outputs = model.infer(Span(one))
        _ = len(outputs)
    except HalError as err:
        raised = True
        kind = err.kind
    assert_true(raised)
    assert_true(kind == HalErrorKind.device_fault or kind == HalErrorKind.invalid_argument)
    assert_true(not model.accelerator_attached)


def test_quantized_fp8_artifact_load() raises:
    var model = load_model(FP8_MODEL, False)
    assert_true(model.quantization == QuantFormat.mxfp8)
    assert_true(model.path.endswith("model_fp8_ident.mef"))


def test_gpu_model_executes_or_degrades() raises:
    comptime if has_accelerator():
        var model = load_model(GPU_MODEL)
        assert_true(model.accelerator_attached)
        var x1 = unsafe_stack_allocation[8, Float32]()
        var x2 = unsafe_stack_allocation[8, Float32]()
        for i in range(8):
            x1.unsafe_store(i, Float32(Float64(i + 1)))
            x2.unsafe_store(i, Float32(Float64(8 - i)))
        var inputs = _inputs_add(x1, x2)
        var outputs = model.infer(Span(inputs))
        var out = outputs[0].data_ptr().unsafe_bitcast[Float32]()
        for i in range(8):
            assert_almost_equal(out.unsafe_load(i), 9.0)
        assert_true(model.accelerator_attached)
    else:
        # Sin acelerador disponible, el artefacto GPU no se puede cargar.
        var raised = False
        try:
            var model = load_model(GPU_MODEL)
            _ = model.path
        except HalError as err:
            raised = True
        assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
