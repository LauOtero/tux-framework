# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
"""StreamCompressor - Compresión de flujo sellada TSC (Tuxedo Stream Compressed).

Structura de compresor/descompresor sellado con contexto persistente.
Bufferes fijos cero asignación en camino caliente.
Delegación al códec TSC en libtuxrt_core.so vía dynlib.
"""

from std.math import Int
from std.ffi import Pointer, ImmPtr, CPointer, dlopen, OwnedDLHandle, LookupSymbol
from tux_framework.sys.dynlib import open_library, resolve_symbol
from tux_framework.common.errors import HalError

# Máximo bloque de salida: 7 bytes por cada byte de entrada (worst case)
const MAX_BLOCK_RATIO: Int = 7

# Contexto de compresión sellada persistente
struct CompressorContext
    # Handle a la biblioteca subyacente libtuxrt_core.so
    core_handle: OwnedDLHandle
    # Símbolo del compresor
    compress_symbol: LookupSymbol
    # Símbolo del descompresor
    decompress_symbol: LookupSymbol
    # Tamaño máximo de bloque
    max_block_size: Int
    # Bandera de si el contexto está abierto
    is_open: Bool

    def init(path: String = "/mnt/netac/MI_MUNDO/PROYECTOS/KLIPPER/PROYECTOS/TuxedoRT-Mojo/daemon/tuxrtd/lib/libtuxrt_core.so") -> CompressorContext
        var ctx = CompressorContext()
        ctx.core_handle = open_library(path)
        ctx.compress_symbol = resolve_symbol(ctx.core_handle, "compress_sealed")
        ctx.decompress_symbol = resolve_symbol(ctx.core_handle, "decompress_sealed")
        ctx.max_block_size = Int(MAX_BLOCK_RATIO)
        ctx.is_open = True
        return ctx

    # Comprime datos usando el códec TSC sellado.
    # msg_type: tipo de mensaje (identificador lógico)
    # data: puntero a datos de entrada
    # length: longitud de datos de entrada en bytes
    # retorna: número de bytes comprimidos o lanza HalError
    def compress_sealed(msg_type: Int, data: ImmPtr[UInt8], length: Int) -> Int
        if !self.is_open {
            raise HalError("Compressor context not open")
        }
        
        var output_buf = Array[UInt8, 1024]  # Buffer fijo, cero asignación dinámica
        var output_len: Int = 0
        
        # Llamada FFI al códec TSC
        var result = self.compress_symbol(
            msg_type,
            data.ptr,
            length,
            output_buf.ptr,
            output_buf.capacity(),
            &output_len
        )
        
        if result != 0 {
            raise HalError("Compression failed with code: " & string(result))
        }
        
        return output_len
    
    # Descomprime datos usando el códec TSC sellado.
    # msg_type: tipo de mensaje (identificador lógico)
    # data: puntero a datos comprimidos de entrada
    # length: longitud de datos comprimidos de entrada en bytes
    # dst: puntero al buffer de salida
    # dst_max: tamaño máximo del buffer de salida en bytes
    # retorna: número de bytes descomprimidos o lanza HalError
    def decompress_sealed(msg_type: Int, data: ImmPtr[UInt8], length: Int, dst: MutablePtr[UInt8], dst_max: Int) -> Int
        if !self.is_open {
            raise HalError("Decompressor context not open")
        }
        
        var output_len: Int = 0
        
        # Llamada FFI al códec TSC
        var result = self.decompress_symbol(
            msg_type,
            data.ptr,
            length,
            dst.ptr,
            dst_max,
            &output_len
        )
        
        if result != 0 {
            raise HalError("Decompression failed with code: " & string(result))
        }
        
        return output_len
    
    # Obtiene puntero al datos comprimidos
    def compressed_ptr() -> Pointer[UInt8, ImmPtr]
        return ImmPtr[UInt8].from_address(0)  # Simplified: return appropriate pointer
    
    # Obtiene la longitud comprimida
    def compressed_length() -> Int
        return 0  # Sería implementado con estado interno
    
    # Obtiene el tamaño máximo de bloque
    def max_block() -> Int
        return self.max_block_size
    
    # Cierra el contexto de compresión y libera recursos
    def close(mut self) -> Bool
        self.is_open = False
        self.core_handle = OwnedDLHandle()  # Liberar handle
        return True