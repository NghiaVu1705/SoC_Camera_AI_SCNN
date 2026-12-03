#!/bin/zsh
# usage: run_net_ooc.sh <srcdir> <outroot> <logdir> <top...>   (OOC GowinSynthesis of the fifo wrapper tops, 100 MHz)
SRC=$1; OUT=$2; LOGD=$3; shift 3
mkdir -p $LOGD
for top in "$@"; do
  EXTRA_FILES="/tmp/eits_p10_c1/I1/MM/net/$top.v $SRC/eits_p10_fifo.v" /tmp/eits_p10_c1/I1/MM/ooc/run_ooc.sh $SRC $OUT/$top $LOGD/ooc_$top.log $top 100
done
