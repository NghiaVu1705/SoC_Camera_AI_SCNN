"""M1LF1 one-cell HOST mathematical LIF reference in state units.

Method: docs/data_models.md [356005:362217], SHA256
 d7eda721f7da49d5fdeb0349ed99fb4583dd60ddbb00bed4822396c64d0fa174.
Current C1 contract: docs/contracts.md [6652:8926], SHA256
 e977888b85f9f74b59d712b97f36cddddd9823301ffaf1e1c3ee8af521f2b7a8.

Current is already in signed32 state units. The leaked old-state term is
in [-28672, 28672]; exact integration is in [-2147512320, 2147512319],
within signed33. The returned state is in [-32768, 32766].
Python exact integers provide mathematical semantics, not native-width,
current calibration, whole-map validity, frame lifecycle, trained SNN,
integer graph/export, performance or FPGA qualification.
Saturation is a clipping diagnostic, not a fabricated native lane error.
"""

__all__ = ("lif_step_s16",)


def lif_step_s16(
    old: int,
    current: int,
    threshold: int,
    *,
    state_valid: bool,
) -> tuple[int, bool, bool]:
    """Return (next_state, spike, saturated) for one admitted cell.

    All four native types precede all three ranges, including old S16
    validation when cold. Only then is stale old state replaced by zero.
    The caller's validity flag and supplied state units are declarations;
    this function does not establish map ownership or scale admission.
    """
    if type(old) is not int:
        raise TypeError("OLD_TYPE")
    if type(current) is not int:
        raise TypeError("CURRENT_TYPE")
    if type(threshold) is not int:
        raise TypeError("THRESHOLD_TYPE")
    if type(state_valid) is not bool:
        raise TypeError("STATE_VALID_TYPE")

    if not -32768 <= old <= 32767:
        raise ValueError("OLD_RANGE")
    if not -2147483648 <= current <= 2147483647:
        raise ValueError("CURRENT_RANGE")
    if not 1 <= threshold <= 32767:
        raise ValueError("THRESHOLD_RANGE")

    effective_old = old if state_valid else 0
    # Native Python signed-int right shift floors negative values.
    leaked = effective_old - (effective_old >> 3)
    integrated = leaked + current
    saturated = integrated < -32768 or integrated > 32767
    if integrated < -32768:
        voltage = -32768
    elif integrated > 32767:
        voltage = 32767
    else:
        voltage = integrated

    spike = voltage >= threshold
    next_state = voltage - threshold if spike else voltage
    return (next_state, spike, saturated)
