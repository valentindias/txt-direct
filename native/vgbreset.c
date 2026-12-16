#include <libusb.h>
#include <stdio.h>
int main(void){libusb_init(NULL);libusb_device_handle*h=libusb_open_device_with_vid_pid(NULL,0x1f4d,0x0102);if(!h){puts("introuvable");return 1;}int r=libusb_reset_device(h);printf("reset: %s\n",libusb_error_name(r));libusb_close(h);libusb_exit(NULL);return 0;}
