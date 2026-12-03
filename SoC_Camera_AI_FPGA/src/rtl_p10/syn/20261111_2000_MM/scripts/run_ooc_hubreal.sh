#!/bin/zsh
# usage: run_ooc_hubreal.sh <srcdir with the lane-D modules> <outdir> <logfile>
# OOC GowinSynthesis of the REAL hub of the hub lane (snapshot in hub_real/, read-only copy) over a lane-D source set.
SRCDIR=${1:?srcdir}; OUTDIR=${2:?outdir}; LOG=${3:?logfile}
H=/tmp/eits_p10_c1/I1/MM/hub_real
export EXTRA_FILES="$H/eits_p10_ddr_hub.v $H/eits_p10_ahb64_bridge_rc.v $SRCDIR/eits_p10_cdc_sync.v $SRCDIR/eits_p10_ddr_arb.v $SRCDIR/eits_p10_ddr_ctx.v $SRCDIR/eits_p10_ddr_dataq.v $SRCDIR/eits_p10_ddr_wstage.v $SRCDIR/eits_p10_fifo.v"
exec /tmp/eits_p10_c1/I1/MM/ooc/run_ooc.sh $SRCDIR $OUTDIR $LOG eits_p10_ddr_hub 100
