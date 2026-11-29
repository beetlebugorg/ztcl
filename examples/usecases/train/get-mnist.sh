#!/bin/sh
# Downloads the four IDX files of MNIST into data/mnist. The folder data/
# is not in git. The request has a plain user agent and no other data.
# SPDX-License-Identifier: BSD-2-Clause
set -e
cd "$(dirname "$0")"
mkdir -p data/mnist
cd data/mnist
for f in train-images-idx3-ubyte train-labels-idx1-ubyte t10k-images-idx3-ubyte t10k-labels-idx1-ubyte; do
    [ -f "$f" ] && continue
    for base in https://storage.googleapis.com/cvdf-datasets/mnist https://ossci-datasets.s3.amazonaws.com/mnist; do
        if curl -fsSL -A curl --max-time 120 -o "$f.gz" "$base/$f.gz"; then
            gzip -d "$f.gz"
            break
        fi
    done
    [ -f "$f" ] || { echo "cannot download $f" >&2; exit 1; }
done
ls -l
