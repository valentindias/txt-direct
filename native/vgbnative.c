// Pilote VBI natif (espace utilisateur) pour August VGB100 / CX23102 — rejoue l'initialisation du pilote Linux puis lit le VBI brut.
#include <libusb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <time.h>
#define VID 0x1f4d
#define PID 0x0102
#define NXFER 32
#define XSIZE 16384
static volatile int stop=0; static FILE *out; static long long bytes=0, nerr=0, nstall=0, nok=0;
static libusb_device_handle *h;
static void onsig(int s){(void)s;stop=1;}
static void LIBUSB_CALL cb(struct libusb_transfer *t){
  if(t->status==LIBUSB_TRANSFER_COMPLETED){ if(t->actual_length){fwrite(t->buffer,1,t->actual_length,out); bytes+=t->actual_length;} nok++; }
  else if(t->status==LIBUSB_TRANSFER_STALL){ nstall++; libusb_clear_halt(h,0x85); }
  else if(t->status==LIBUSB_TRANSFER_CANCELLED){ return; }
  else nerr++;
  if(!stop && libusb_submit_transfer(t)<0) nerr++;
}
static int replay(const char*seqf,int*np,int*fp){
  FILE *sf=fopen(seqf,"rb"); if(!sf){perror(seqf);return 1;}
  unsigned char hd[15], buf[4096]; int n=0, fails=0;
  while(fread(hd,1,15,sf)==15){
    int kind=hd[0], rt=hd[1], rq=hd[2]; int wv=hd[3]|hd[4]<<8, wi=hd[5]|hd[6]<<8, wl=hd[7]|hd[8]<<8;
    unsigned delay=hd[9]|hd[10]<<8|hd[11]<<16|(unsigned)hd[12]<<24; int dl=hd[13]|hd[14]<<8;
    if(dl) fread(buf,1,dl,sf);
    if(delay) usleep(delay);
    int r;
    if(kind==2) r=libusb_set_interface_alt_setting(h,wi,wv);
    else r=libusb_control_transfer(h,rt,rq,wv,wi,(rt&0x80)?buf:buf,(rt&0x80)?wl:dl,1000);
    if(r<0){fails++; if(fails<10) fprintf(stderr,"cmd %d (rt=%02x rq=%02x wv=%04x wi=%04x): %s\n",n,rt,rq,wv,wi,libusb_error_name(r));}
    n++;
  }
  fclose(sf); *np+=n; *fp+=fails; return 0;
}
int main(int argc,char**argv){
  const char *seqf=argc>1?argv[1]:"init.seq", *outf=argc>2?argv[2]:"-"; double dur=argc>3?atof(argv[3]):0;
  signal(SIGINT,onsig); signal(SIGTERM,onsig);
  if(libusb_init(NULL)) return 1;
  h=libusb_open_device_with_vid_pid(NULL,VID,PID);
  if(!h){fprintf(stderr,"Boîtier introuvable ou occupé (VM ?)\n");return 2;}
  for(int i=0;i<6;i++){int r=libusb_claim_interface(h,i); if(r){fprintf(stderr,"Boîtier occupé par un autre programme (interface %d : %s) — débrancher/rebrancher la clé\n",i,libusb_error_name(r)); libusb_close(h); return 4;}}
  int n=0, fails=0; if(replay(seqf,&n,&fails)) return 3;
  fprintf(stderr,"init : %d commandes, %d échecs\n",n,fails);
  out = strcmp(outf,"-")?fopen(outf,"wb"):stdout;
  struct libusb_transfer *x[NXFER];
  for(int i=0;i<NXFER;i++){x[i]=libusb_alloc_transfer(0); libusb_fill_bulk_transfer(x[i],h,0x85,malloc(XSIZE),XSIZE,cb,NULL,0); libusb_submit_transfer(x[i]);}
  { int n2=0,f2=0; replay("start.seq",&n2,&f2); fprintf(stderr,"démarrage : %d commandes, %d échecs\n",n2,f2); }
  struct timespec t0,t; clock_gettime(CLOCK_MONOTONIC,&t0); double last=0;
  while(!stop){
    struct timeval tv={0,100000}; libusb_handle_events_timeout(NULL,&tv);
    clock_gettime(CLOCK_MONOTONIC,&t); double el=(t.tv_sec-t0.tv_sec)+(t.tv_nsec-t0.tv_nsec)/1e9;
    if(el-last>=1){last=el; fprintf(stderr,"%.0fs  %.2f Mo/s  ok=%lld err=%lld stall=%lld\n",el,bytes/el/1e6,nok,nerr,nstall);}
    if(dur>0 && el>=dur) stop=1;
  }
  for(int i=0;i<NXFER;i++) libusb_cancel_transfer(x[i]);
  struct timeval tv={0,300000}; libusb_handle_events_timeout(NULL,&tv);
  libusb_set_interface_alt_setting(h,3,0);
  if(out!=stdout) fclose(out);
  fprintf(stderr,"total %lld octets\n",bytes);
  libusb_close(h); libusb_exit(NULL); return 0;
}
