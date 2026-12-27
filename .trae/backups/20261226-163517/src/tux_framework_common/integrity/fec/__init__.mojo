"""FEC GF(2⁸) y Reed-Solomon compartidos (solo re-exports)."""

from integrity.fec.gf256 import (
    GF_ORDER,
    GF_POLY,
    gf8_exp,
    gf8_inv,
    gf8_log,
    gf8_mul,
    gf8_muladd,
)
from integrity.fec.reed_solomon import (
    FEC_MODE_LIGHT,
    FEC_MODE_OFF,
    FEC_MODE_ROBUST,
    RS_MAX_K,
    RS_MAX_N,
    cauchy_coeff,
    fec_overhead_percent,
    rs_decode,
    rs_encode,
    rs_mode_dims,
    rs_valid,
)
