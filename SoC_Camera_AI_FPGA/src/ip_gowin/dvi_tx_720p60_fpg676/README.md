# Exact-part DVI TX 720p60

Status: **generated exact-part staging artifact; not active in the integrated
project**.

GowinIDE 1.9.12.03 generated DVI TX IP 3.0 for
`GW5AST-LV138FPG676AC1/I0` (`gw5ast138b-007`, device version B,
FCPBGA676A). The generated module is `EITS_DVI_TX_720P60`.

Configuration and public ABI:

- `TLVDS=true`, `ELVDS=false`;
- RGB888 plus `HS`, `VS` and `DE` inputs;
- separate serial and RGB clocks;
- three differential TMDS data pairs plus one differential clock pair.

The 720p60 frequency contract is external to this IPC: 74.25 MHz pixel and
371.25 MHz serial clocks, giving 742.5 Mb/s per data lane. The exact-device
manual recommendation is 800 Mb/s per lane, but only integrated P&R and board
measurement can qualify this clock/data path.

IP-local synthesis completed with 73 REG, 69 ALU and 229 LUT. Warning EX3791
is retained for review. This is not integrated synthesis, timing closure or
board proof.

| Artifact | SHA-256 |
|---|---|
| `eits_dvi_tx_720p60.ipc` | `58c5f6d6ff52c482a1af6ac0dcdb0d49e1385767b6c41aeb1cc094ae8801f9ac` |
| `eits_dvi_tx_720p60.v` | `a0d8e72f7c46bb524eeaa6ca311ec27a61f5b60c42e6cbf42f6d1d06bb0003d1` |
| `eits_dvi_tx_720p60.vo` | `d9f3bc6040bd6b4e5ef07e03dc29e0d72db9f9fb18b30ee6ae38453c04069d54` |
| `eits_dvi_tx_720p60_tmp.v` | `43abd53962f8becd10a1b8687b92b9a44f20215c7c37d158f9c399e8d606d36a` |
| IP-local synthesis log | `23401ece04f38c1ae0826836add0552b9cad344c00d7caf0946c9fcb84ea99e2` |
| IP-local resource XML | `89c373e985ab7e704a0c334185ebf0901bd44636d8731d1140bcab29231eb042` |

Activation requires a project-owned ABI wrapper, symbol/serializer DV,
constraint hierarchy review, exact-part integrated P&R and HDMI board test.
Protected vendor HDL remains hash-only evidence, not a DV oracle.
