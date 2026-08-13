echo "Building..." && dtc -@ -I dts -O dtb -o ili9481.dtbo ili9481-overlay.dts && echo "Copying to overlays..." && cp ili9481.dtbo /boot/firmware/overlays/
