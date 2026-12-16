// vgbcapture — capture VBI native (sans machine virtuelle) pour August VGB100 / Conexant CX23102.
//
// Rejoue les commandes USB que le pilote Linux cx231xx envoie au boîtier (firmware inclus),
// lit le flux VBI (bulk EP 0x85, interface 3 alt 3), reconstitue les images VBI
// (36 lignes × 1440 octets, même format que /dev/vbi0 sous Linux) et les écrit sur la sortie standard.
//
// Usage : vgbcapture <dossier des .seq> <entrée 0=composite 1=S-Vidéo> [durée en s, 0 = illimitée]
// Sur stderr : « READY », puis chaque seconde « STAT images ok erreurs stalls », et « ERR … » en cas de problème.
// Arrêt propre sur SIGINT/SIGTERM, à la fin de la durée, ou si le programme parent disparaît.
#include <libusb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <time.h>
#include <errno.h>

#define VID 0x1f4d
#define PID 0x0102
#define EP_VBI 0x85
#define EP_VID 0x84
#define VXSIZE 61440
#define NVX 64
static struct libusb_transfer *vidle[NVX]; static int nvidle = 0; static volatile int vhalt = 0;
static long long vst[8], nvhalts = 0; static FILE *vout; static long long vbytes=0, vok=0, verr=0;
#define IF_VBI 3
#define NXFER 32
#define XSIZE 16384
#define LINE_W 1440
#define LINES_PER_FIELD 18
#define FRAME_BYTES (LINE_W * LINES_PER_FIELD * 2)

static volatile sig_atomic_t stop_req = 0;
static int unplugged = 0, write_failed = 0;
static libusb_device_handle *h;
static long long nok = 0, nerr = 0, nstall = 0, nframes = 0;

static void on_signal(int s) { (void)s; stop_req = 1; }

// ---------- Reconstitution des images VBI ----------
// Chaque ligne commence par un code SAV « ff 00 00 xx » suivi de 1440 octets.
// xx = 0x20 : ligne VBI de la trame 1 ; 0x60 : trame 2 ; autres codes (0xa0/0xe0…) : suppression, ignorée.
static unsigned char frame[FRAME_BYTES];
static int sync_state = 0;        // nombre d'octets ff/00/00 déjà vus
static int cur_field = 0;         // 0 = hors ligne VBI, 1 ou 2
static int prev_field = 0;
static int line_idx[3];           // lignes reçues par trame
static int line_pos = 0;          // position dans la ligne en cours
static unsigned char *line_ptr = NULL;

static void reset_frame(void) {
    memset(frame, 0x80, sizeof frame);
    line_idx[1] = line_idx[2] = 0;
}

static void emit_frame(void) {
    if (fwrite(frame, 1, FRAME_BYTES, stdout) != FRAME_BYTES) { write_failed = 1; stop_req = 1; }
    fflush(stdout);
    nframes++;
    reset_frame();
}

static void feed(const unsigned char *p, int n) {
    for (int i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (sync_state == 3) {                 // octet de code après ff 00 00
            sync_state = 0;
            // les 3 octets ff 00 00 ont été copiés à tort dans la ligne en cours : on les retire
            if (line_ptr) { line_pos -= 3; if (line_pos < 0) line_pos = 0; memset(line_ptr + line_pos, 0x80, LINE_W - line_pos); }
            line_ptr = NULL;
            int fld = (c == 0x20) ? 1 : (c == 0x60) ? 2 : 0;
            if (fld) {
                if (prev_field == 2 && fld == 1) emit_frame();
                prev_field = fld;
                cur_field = fld;
                if (line_idx[fld] < LINES_PER_FIELD) {
                    int row = (fld - 1) * LINES_PER_FIELD + line_idx[fld]++;
                    line_ptr = frame + row * LINE_W;
                    line_pos = 0;
                }
            } else cur_field = 0;
            continue;
        }
        if (line_ptr) {
            line_ptr[line_pos++] = c;
            if (line_pos == LINE_W) line_ptr = NULL;
        }
        if (c == 0xff) sync_state = 1;
        else if (c == 0x00 && (sync_state == 1 || sync_state == 2)) sync_state++;
        else sync_state = 0;
    }
}

// ---------- USB ----------
static void LIBUSB_CALL on_vtransfer(struct libusb_transfer *t) {
    if (t->status == LIBUSB_TRANSFER_CANCELLED) return;
    if (t->status == LIBUSB_TRANSFER_NO_DEVICE) { unplugged = 1; stop_req = 1; return; }
    if (t->status == LIBUSB_TRANSFER_COMPLETED) { vok++; vbytes += t->actual_length; if (vout && t->actual_length) fwrite(t->buffer, 1, t->actual_length, vout); }
    else { verr++; vst[t->status & 7]++; if (t->status == LIBUSB_TRANSFER_STALL) vhalt = 1; }
    // Canal bloqué : on garde le transfert de côté ; la boucle principale débloque puis relance tout.
    if (vhalt || stop_req) { vidle[nvidle++] = t; return; }
    if (libusb_submit_transfer(t) < 0) { verr++; vidle[nvidle++] = t; vhalt = 1; }
}
static void LIBUSB_CALL on_transfer(struct libusb_transfer *t) {
    switch (t->status) {
    case LIBUSB_TRANSFER_COMPLETED:
        nok++;
        if (t->actual_length) feed(t->buffer, t->actual_length);
        break;
    case LIBUSB_TRANSFER_STALL:
        nstall++;
        libusb_clear_halt(h, EP_VBI);
        break;
    case LIBUSB_TRANSFER_CANCELLED:
        return;
    case LIBUSB_TRANSFER_NO_DEVICE:
        unplugged = 1; stop_req = 1;
        return;
    default:
        nerr++;
    }
    if (!stop_req && libusb_submit_transfer(t) < 0) nerr++;
}

// Rejoue un fichier .seq : enregistrements de 15 octets
// (type, bmRequestType, bRequest, wValue, wIndex, wLength, délai µs, longueur des données) + données.
static int replay(const char *dir, const char *name) {
    char path[4096];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "ERR séquence introuvable : %s\n", path); return -1; }
    unsigned char hd[15], buf[4096];
    int n = 0, fails = 0;
    while (!stop_req && fread(hd, 1, 15, f) == 15) {
        int kind = hd[0], rt = hd[1], rq = hd[2];
        int wv = hd[3] | hd[4] << 8, wi = hd[5] | hd[6] << 8, wl = hd[7] | hd[8] << 8;
        unsigned delay = hd[9] | hd[10] << 8 | hd[11] << 16 | (unsigned)hd[12] << 24;
        int dl = hd[13] | hd[14] << 8;
        if (dl > (int)sizeof buf || (dl && fread(buf, 1, dl, f) != (size_t)dl)) { fails++; break; }
        if (delay) usleep(delay);
        int r;
        if (kind == 2) r = libusb_set_interface_alt_setting(h, wi, wv);
        else r = libusb_control_transfer(h, rt, rq, wv, wi, buf, (rt & 0x80) ? wl : dl, 1000);
        if (r == LIBUSB_ERROR_NO_DEVICE) { unplugged = 1; fclose(f); return -1; }
        if (r < 0) fails++;
        n++;
    }
    fclose(f);
    if (fails) fprintf(stderr, "WARN %s : %d/%d commandes refusées\n", name, fails, n);
    return fails > n / 10 ? -1 : 0;   // tolère quelques refus isolés
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: %s <dossier seq> <entrée 0|1> [durée s]\n", argv[0]); return 64; }
    const char *dir = argv[1];
    int input = atoi(argv[2]) ? 1 : 0;
    double duration = argc > 3 ? atof(argv[3]) : 0;
    pid_t parent = getppid();

    struct sigaction sa = {0};
    sa.sa_handler = on_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stderr, NULL, _IOLBF, 0);
    reset_frame();

    if (libusb_init(NULL)) { fprintf(stderr, "ERR libusb\n"); return 1; }
    h = libusb_open_device_with_vid_pid(NULL, VID, PID);
    if (!h) { fprintf(stderr, "ERR nodevice\n"); libusb_exit(NULL); return 2; }
    // Remise à zéro USB : repart d'un boîtier dans l'état « juste branché » (sinon les réglages
    // d'une capture précédente, en S-Vidéo par exemple, dégradent le flux).
    {
        int r = libusb_reset_device(h);
        if (r == LIBUSB_ERROR_NOT_FOUND || r == LIBUSB_ERROR_NO_DEVICE) {
            libusb_close(h); h = NULL;
            for (int k = 0; k < 40 && !h && !stop_req; k++) { usleep(200000); h = libusb_open_device_with_vid_pid(NULL, VID, PID); }
            if (!h) { fprintf(stderr, "ERR nodevice\n"); libusb_exit(NULL); return 2; }
        }
    }
    int claimed = 0;
    for (int i = 0; i < 6; i++) {
        if (libusb_claim_interface(h, i)) {
            fprintf(stderr, "ERR busy\n");
            for (int j = 0; j < claimed; j++) libusb_release_interface(h, j);
            libusb_close(h); libusb_exit(NULL); return 4;
        }
        claimed++;
    }

    int rc = 0;
    char inname[32];
    snprintf(inname, sizeof inname, "input%d.seq", input);
    if (replay(dir, "probe.seq") || replay(dir, inname)) {
        fprintf(stderr, unplugged ? "ERR unplugged\n" : "ERR init\n");
        rc = unplugged ? 5 : 3;
        goto out;
    }

    vout = fopen(argc > 4 ? argv[4] : "/dev/null", "wb");
    if (replay(dir, "video.seq")) fprintf(stderr, "WARN video.seq\n");
    libusb_set_interface_alt_setting(h, 3, 0);
    struct libusb_transfer *vx[NVX];
    for (int i = 0; i < NVX; i++) {
        vx[i] = libusb_alloc_transfer(0);
        libusb_fill_bulk_transfer(vx[i], h, EP_VID, malloc(VXSIZE), VXSIZE, on_vtransfer, NULL, 0);
        if (libusb_submit_transfer(vx[i]) < 0) verr++;
    }
    struct libusb_transfer *xf[NXFER];
    for (int i = 0; i < NXFER; i++) {
        xf[i] = libusb_alloc_transfer(0);
        libusb_fill_bulk_transfer(xf[i], h, EP_VBI, malloc(XSIZE), XSIZE, on_transfer, NULL, 0);
        if (libusb_submit_transfer(xf[i]) < 0) nerr++;
    }
    if (replay(dir, "startv.seq")) { fprintf(stderr, "ERR start\n"); stop_req = 1; rc = 3; }
    else fprintf(stderr, "READY\n");

    struct timespec t0, t;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    double last = 0;
    while (!stop_req) {
        struct timeval tv = {0, 100000};
        libusb_handle_events_timeout(NULL, &tv);
        clock_gettime(CLOCK_MONOTONIC, &t);
        double el = (t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) / 1e9;
        if (el - last >= 1) {
            last = el;
            fprintf(stderr, "STAT %lld %lld %lld %lld | video %.2f Mo/s ok=%lld err=%lld\n", nframes, nok, nerr, nstall, vbytes/1e6/el, vok, verr); if (verr) fprintf(stderr, "  statuts err=%lld stall=%lld déblocages=%lld\n", vst[1], vst[4], nvhalts);
            if (getppid() != parent) stop_req = 1;     // l'application a disparu : on libère le boîtier
        }
        if (duration > 0 && el >= duration) stop_req = 1;
        if (vhalt && !stop_req) {
            vhalt = 0; nvhalts++;
            libusb_clear_halt(h, EP_VID);
            int n = nvidle; nvidle = 0;
            for (int i = 0; i < n; i++) if (libusb_submit_transfer(vidle[i]) < 0) { verr++; vidle[nvidle++] = vidle[i]; }
        }
    }

    // Arrêt : annule les transferts, attend leur retour, coupe le flux.
    for (int i = 0; i < NXFER; i++) libusb_cancel_transfer(xf[i]);
    for (int i = 0; i < NVX; i++) libusb_cancel_transfer(vx[i]);
    for (int k = 0; k < 10; k++) { struct timeval tv = {0, 50000}; libusb_handle_events_timeout(NULL, &tv); }
    if (!unplugged) libusb_set_interface_alt_setting(h, IF_VBI, 0);
    for (int i = 0; i < NXFER; i++) { free(xf[i]->buffer); libusb_free_transfer(xf[i]); }
    if (unplugged) { fprintf(stderr, "ERR unplugged\n"); rc = 5; }
    else if (write_failed) { fprintf(stderr, "ERR write %s\n", strerror(errno)); rc = 6; }
    fprintf(stderr, "END %lld\n", nframes);

out:
    for (int i = 0; i < claimed; i++) libusb_release_interface(h, i);
    libusb_close(h);
    libusb_exit(NULL);
    return rc;
}
