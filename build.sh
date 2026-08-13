echo "Building..." && make && echo "Coping to tiny driver location..." && cp ili9481.ko /lib/modules/6.18.34+rpt-rpi-v8/kernel/drivers/gpu/drm/tiny/ && echo "Running depmod -a" && depmod -a
