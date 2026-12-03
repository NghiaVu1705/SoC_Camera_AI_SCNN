"""M1RQ1 scalar HOST mathematical reference for narrow requantization.

Method: docs/data_models.md [337644:343659], SHA256
bf8cd3d174d54a66be074dbbf3960dc8c3973f5e33d044c241d036a660cbb9bf.
Numeric contract: docs/contracts.md [2283:5557], SHA256
2d34d740c09a66d5c960290fac0a64a4772e18009882802cd2b0d56bf3276c38.

Validated INT32 times U24 has exact product bounds
[-(2**55 - 2**31), 2**55 - 2**31 - 2**24 + 1], within signed64.
Python exact integers provide mathematical semantics, not fixed-width,
integer graph/export, native pipeline, performance or FPGA qualification.
This narrow S8 result does not replace wide ADD alignment or LIF state math.
Fixed means use their separate positive-half-up contract.
"""

__all__ = ("requant_s8",)


def requant_s8(acc: int, multiplier: int, shift: int, *, relu: bool = False) -> int:
    """Multiply, round once to nearest-even, restore sign, then clamp.

    All native types are checked in argument order before any range or
    arithmetic. Rejected inputs are never coerced and their hooks are not
    called. Multiplier zero retains the complete validation contract.
    """
    if type(acc) is not int:
        raise TypeError("ACC_TYPE")
    if type(multiplier) is not int:
        raise TypeError("MULTIPLIER_TYPE")
    if type(shift) is not int:
        raise TypeError("SHIFT_TYPE")
    if type(relu) is not bool:
        raise TypeError("RELU_TYPE")

    if not -2147483648 <= acc <= 2147483647:
        raise ValueError("ACC_RANGE")
    if not 0 <= multiplier <= 16777215:
        raise ValueError("MULTIPLIER_RANGE")
    if not 0 <= shift <= 55:
        raise ValueError("SHIFT_RANGE")

    product = acc * multiplier
    if shift == 0:
        # No half calculation or negative shift exists on this path.
        rounded = product
    else:
        magnitude = -product if product < 0 else product
        quotient, remainder = divmod(magnitude, 1 << shift)
        half = 1 << (shift - 1)
        if remainder > half or (remainder == half and quotient & 1):
            quotient += 1
        rounded = -quotient if product < 0 else quotient

    lower = 0 if relu else -128
    if rounded < lower:
        return lower
    if rounded > 127:
        return 127
    return rounded
