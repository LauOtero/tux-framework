"""Ejemplo: inferencia real con MAX 26.8 (artefacto MEF AOT, GPU/CPU)."""

from std.collections import List, Span
from std.memory import unsafe_stack_allocation
from std.pathlib import Path

from contracts.tensor import Tensor
from facade import (
    engine_status,
    infer,
    inference_available,
    load_model,
)


comptime MODEL_PATH = "tests/fixtures/model_add_cpu.mef"


def main() raises:
    print(engine_status())
    print("inferencia disponible:", inference_available())
    if not Path(MODEL_PATH).exists():
        print("artefacto de demostración ausente:", MODEL_PATH)
        return
    if not inference_available():
        print("ejecute este ejemplo compilado con `mojo build` (AOT)")
        return

    var model = load_model(MODEL_PATH)
    print("modelo:", model.path, "cuantización:", model.quantization)

    var x1 = unsafe_stack_allocation[8, Float32]()
    var x2 = unsafe_stack_allocation[8, Float32]()
    for i in range(8):
        x1.unsafe_store(i, Float32(Float64(i + 1)))
        x2.unsafe_store(i, Float32(Float64(8 - i)))
    var inputs = List[Tensor]()
    inputs.append(Tensor.wrap_f32(x1, 8, "input0"))
    inputs.append(Tensor.wrap_f32(x2, 8, "input1"))

    var outputs = infer(model, Span(inputs))
    var data = outputs[0].data_ptr().unsafe_bitcast[Float32]()
    var line = String("salida: ")
    for i in range(outputs[0].numel()):
        line += String(data.unsafe_load(i)) + " "
    print(line)
    # Las salidas son vistas sobre la arena del modelo: manténgalo vivo hasta
    # terminar de leerlas.
    print("modelo activo:", model.path, "acelerador:", model.accelerator_attached)
