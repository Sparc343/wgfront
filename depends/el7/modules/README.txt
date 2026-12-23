Put a ready-made module here, in a folder named exactly like the kernel it was built for:
  modules/3.10.0-1160.el7.x86_64/wireguard.ko
Then run: sh depends/make-depends.sh sums
See ../../README.md. Nothing here is used unless the folder name matches `uname -r`.
