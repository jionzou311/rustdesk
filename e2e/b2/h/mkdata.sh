#!/bin/bash
# mkdata.sh SIZE_MB -> $D/data/f<SIZE>.bin (random) and its sha256
. $(dirname $0)/env.sh
mkdir -p $D/data; f=$D/data/f$1.bin
[ -s $f ] || head -c $(($1 * 1048576)) /dev/urandom > $f
[ -s $f.sha256 ] || sha256sum $f | cut -d' ' -f1 > $f.sha256
ls -la $f; cat $f.sha256
