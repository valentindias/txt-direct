// vgbcapture — capture VBI native (sans machine virtuelle) pour les boîtiers à puce Conexant CX23102 :
// August VGB100 (référence, séquences relevées sur le matériel) et Hauppauge WinTV USB-Live 2.
//
// Rejoue les commandes USB que le pilote Linux cx231xx envoie au boîtier (firmware inclus),
// lit le flux VBI (bulk EP 0x85, interface 3 alt 3), reconstitue les images VBI
// (36 lignes × 1440 octets, même format que /dev/vbi0 sous Linux) et les écrit sur la sortie standard.
//
// Usage : vgbcapture <dossier des .seq> <entrée 0=composite 1=S-Vidéo> [durée en s, 0 = illimitée]
//                    [fichier d'aperçu] [boîtier : vgb100 | usblive2 ; absent = le premier trouvé]
// Les séquences d'un boîtier sont cherchées dans <dossier>/<boîtier>/, puis dans <dossier>/ (VGB100).
// Sur stderr : « READY », puis chaque seconde « STAT images ok erreurs stalls », et « ERR … » en cas de problème.
// Arrêt propre sur SIGINT/SIGTERM, à la fin de la durée, ou si le programme parent disparaît.
#include <libusb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include "secam.h"
#include <time.h>
#include <errno.h>
#include <stdint.h>
#include <fcntl.h>
#ifdef _WIN32
// Windows : le boîtier doit utiliser le pilote WinUSB (installé avec Zadig sur le « Composite Parent »).
// Arrêt : « q » ou fermeture de l'entrée standard (pas de SIGINT entre processus sous Windows).
#include <windows.h>
#include <io.h>
static HANDLE shm_file = INVALID_HANDLE_VALUE, shm_map = NULL;
#else
#include <sys/mman.h>
#endif

// Boîtiers pris en charge (même puce, même protocole ; seule l'initialisation peut différer)
struct devinfo { const char *key; uint16_t vid, pid; int early_alt; };
static const struct devinfo devices[] = {
    { "vgb100",   0x1f4d, 0x0102, 0 },
    // Le pilote Linux règle vidéo alt 3 + VANC alt 1 avant tout (contournement d'erreurs -71 sur EP0)
    { "usblive2", 0x2040, 0xc200, 1 },
};
static const struct devinfo *dev;
#define EP_VBI 0x85
#define EP_VID 0x84
static int IF_VID = 3, IF_VBI = 4, IF_AUD = 2, IF_HANC = 5;   // valeurs du VGB100, recalculées au démarrage
#define NVX 64
#define VXSIZE 61440
#define NXFER 32
#define XSIZE 16384
#define LINE_W 1440
#define LINES_PER_FIELD 18
#define FRAME_BYTES (LINE_W * LINES_PER_FIELD * 2)

static volatile sig_atomic_t stop_req = 0;
static int std_pending = 0;   // norme de l'image à appliquer (mode auto), depuis la boucle principale
static int unplugged = 0, write_failed = 0;
static libusb_device_handle *h;
static long long nok = 0, nerr = 0, nstall = 0, nframes = 0;

// ---------- Aperçu vidéo + son en temps réel (rien n'est enregistré) ----------
// Flux vidéo : lignes « ff 00 00 xx » + 1440 octets UYVY ; xx = 0x80 trame 1, 0xc0 trame 2.
// La trame 1 de chaque image (720 × 288) est convertie en BGRA dans une mémoire partagée avec
// l'application (fichier temporaire projeté en mémoire, supprimé à l'arrêt) : 3 emplacements
// tournants + un anneau audio de 2 s (PCM 48 kHz stéréo 16 bits, transfert isochrone EP 0x83).
#define SHM_MAGIC 0x31445854u          /* « TXD1 » */
#define SHM_HDR 4096
#define VW 720
#define VH 288
#define VSLOTS 3
#define VSLOT_BYTES (VW * VH * 4)
#define ARING (48000 * 4 * 2)
#define SHM_SIZE (SHM_HDR + VSLOTS * VSLOT_BYTES + ARING)
#define EP_AUD 0x83
#define NAX 8
#define AXPKTS 64
struct shm_hdr {
    uint32_t magic, version, vw, vh, nslots, slot_bytes;
    uint64_t vseq;                      // nombre d'images publiées ; image courante = emplacement vseq % 3
    uint32_t arate, achannels, acap, aoffset;
    uint64_t awrite;                    // octets audio écrits depuis le début (position dans l'anneau = awrite % acap)
};
static const char *pv_path = NULL;
static unsigned char *shm = NULL;
static struct shm_hdr *hdr = NULL;
static int vsync = 0, vcode = 0, vpos = 0, vlines = 0, vprev = 0;
static long long vframes = 0, vok = 0, verr = 0, vhalts = 0, vbytes = 0, abytes = 0, aerr = 0;
static unsigned char vcur[1440];
static struct libusb_transfer *vidle[NVX];
static int nvidle = 0;
static long long vstat[8];              // erreurs vidéo par statut libusb
static volatile int vhalt = 0;

// Transferts confiés à libusb et pas encore rendus : à l'arrêt, on ne libère rien avant leur retour.
static int inflight = 0;
static int submit(struct libusb_transfer *t) {
    int r = libusb_submit_transfer(t);
    if (r == 0) inflight++;
    return r;
}

static unsigned char clamp8(int v) { return v < 0 ? 0 : v > 255 ? 255 : v; }

static int shm_open_file(void) {
#ifdef _WIN32
    // fichier projeté en mémoire, lisible par l'application pendant l'écriture
    shm_file = CreateFileA(pv_path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, NULL);
    if (shm_file == INVALID_HANDLE_VALUE) return -1;
    shm_map = CreateFileMappingA(shm_file, NULL, PAGE_READWRITE, 0, SHM_SIZE, NULL);
    if (!shm_map) { CloseHandle(shm_file); shm_file = INVALID_HANDLE_VALUE; return -1; }
    shm = MapViewOfFile(shm_map, FILE_MAP_ALL_ACCESS, 0, 0, SHM_SIZE);
    if (!shm) { CloseHandle(shm_map); CloseHandle(shm_file); shm_map = NULL; shm_file = INVALID_HANDLE_VALUE; return -1; }
#else
    int fd = open(pv_path, O_RDWR | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return -1;
    if (ftruncate(fd, SHM_SIZE) < 0) { close(fd); return -1; }
    shm = mmap(NULL, SHM_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (shm == MAP_FAILED) { shm = NULL; return -1; }
#endif
    memset(shm, 0, SHM_HDR);
    hdr = (struct shm_hdr *)shm;
    hdr->version = 1; hdr->vw = VW; hdr->vh = VH; hdr->nslots = VSLOTS; hdr->slot_bytes = VSLOT_BYTES;
    hdr->arate = 48000; hdr->achannels = 2; hdr->acap = ARING; hdr->aoffset = SHM_HDR + VSLOTS * VSLOT_BYTES;
    __sync_synchronize();
    hdr->magic = SHM_MAGIC;
    return 0;
}

// Lignes de l'image en cours (UYVY), converties en BGRA à la publication.
static unsigned char vraw[VH][VW * 2];
static volatile int img_secam = 0;      // image décodée en SECAM (voir std_apply)

static void store_vline(void) {
    if (!shm || vlines >= VH) return;
    memcpy(vraw[vlines++], vcur, sizeof vraw[0]);
}

static int median5(int a, int b, int c, int d, int e) {
    int t;
#define SORT2(x, y) if (x > y) { t = x; x = y; y = t; }
    SORT2(a, b) SORT2(d, e) SORT2(a, d) SORT2(b, e) SORT2(b, c) SORT2(c, d) SORT2(b, c)
#undef SORT2
    return c;
}

// SECAM : sur une bande faible, le décodage FM de la couleur décroche sur des lignes isolées (longues traînées
// bleues ou vertes). Médiane verticale sur 5 lignes de la couleur seule ; la luminance n'est pas touchée.
static int chroma(int l, int i) {
    if (!img_secam || vlines < 5) return vraw[l][i];
    int r[5];
    for (int k = 0; k < 5; k++) { int n = l + k - 2; r[k] = vraw[n < 0 ? 0 : n >= vlines ? vlines - 1 : n][i]; }
    return median5(r[0], r[1], r[2], r[3], r[4]);
}

/* SECAM : à chaque passage en SECAM, le décodeur se cale au hasard dans l'un de deux états, avec les mêmes registres ;
   dans le mauvais, toute l'image prend un voile violet (environ +55 en U et +48 en V). Le bord gauche, noir et hors
   image, le trahit : médiane vers +17/-6 dans le bon état, +67/+34 dans le mauvais (saturation 100 %).
   std_reroll() rebascule alors la norme, jusqu'à tomber sur le bon état. */
#define VEIL_FRAMES 6           // images de suite avec le voile avant d'agir (l'état se fixe en deux images)
#define VEIL_TRIES 16           // puis on renonce : bord vraiment coloré ?
static volatile int veil_redo = 0;
static int veil_n = 0, veil_ok = 0, veil_tries = 0;
static int col_gain[2] = {100, 100};    // saturation demandée pour U et V, en % (voir color_apply)

static void veil_check(void) {
    if (!img_secam || veil_redo || vlines < VH - 8) return;
    int c[3] = {0, 0, 0};       // pixels au-dessus du seuil : U, V, luminance
    int tu = 128 + 42 * col_gain[0] / 100, tv = 128 + 14 * col_gain[1] / 100, n = 0;
    for (int l = 20; l < vlines - 20; l++, n++) { c[0] += vraw[l][0] > tu; c[1] += vraw[l][2] > tv; c[2] += vraw[l][1] > 60; }
    if (c[0] * 2 > n && c[1] * 2 > n && c[2] * 2 < n) {
        veil_ok = 0;
        if (++veil_n >= VEIL_FRAMES && veil_tries <= VEIL_TRIES) {
            veil_n = 0;
            if (veil_tries++ < VEIL_TRIES) veil_redo = 1;
            else fprintf(stderr, "INFO couleur SECAM non recalée après %d essais\n", VEIL_TRIES);
        }
    } else {
        veil_n = 0;
        if (++veil_ok == 50 && veil_tries) {
            fprintf(stderr, "INFO couleur SECAM recalée (%d essais)\n", veil_tries);
            veil_tries = 0;
        }
    }
}

static void publish_frame(void) {
    if (!shm) return;
    veil_check();
    unsigned slot = (unsigned)((hdr->vseq + 1) % VSLOTS);
    unsigned char *o = shm + SHM_HDR + slot * VSLOT_BYTES;
    for (int l = 0; l < vlines; l++)
        for (int x = 0; x < VW / 2; x++) {
            const unsigned char *m = vraw[l] + x * 4;
            int u = chroma(l, x * 4) - 128, v = chroma(l, x * 4 + 2) - 128;
            int rv = 409 * v + 128, gv = -100 * u - 208 * v + 128, bv = 516 * u + 128;
            for (int k = 0; k < 2; k++, o += 4) {
                int c = (m[1 + 2 * k] - 16) * 298;
                o[0] = clamp8((c + bv) >> 8); o[1] = clamp8((c + gv) >> 8); o[2] = clamp8((c + rv) >> 8); o[3] = 255;
            }
        }
    // lignes manquantes (signal instable) : noir
    for (int i = 0; i < (VH - vlines) * VW; i++, o += 4) { o[0] = o[1] = o[2] = 0; o[3] = 255; }
    __sync_synchronize();
    hdr->vseq++;
}

static void LIBUSB_CALL on_atransfer(struct libusb_transfer *t) {
    inflight--;
    if (t->status == LIBUSB_TRANSFER_CANCELLED) return;
    if (t->status == LIBUSB_TRANSFER_NO_DEVICE) { unplugged = 1; stop_req = 1; return; }
    if (t->status == LIBUSB_TRANSFER_COMPLETED && shm) {
        unsigned char *ring = shm + hdr->aoffset;
        for (int i = 0; i < t->num_iso_packets; i++) {
            struct libusb_iso_packet_descriptor *pd = &t->iso_packet_desc[i];
            if (pd->status != LIBUSB_TRANSFER_COMPLETED || !pd->actual_length) continue;
            const unsigned char *src = libusb_get_iso_packet_buffer_simple(t, i);
            unsigned n = pd->actual_length & ~3u;
            uint64_t w = hdr->awrite;
            for (unsigned k = 0; k < n; ) {
                unsigned pos = (unsigned)((w + k) % ARING), chunk = n - k;
                if (chunk > ARING - pos) chunk = ARING - pos;
                memcpy(ring + pos, src + k, chunk);
                k += chunk;
            }
            __sync_synchronize();
            hdr->awrite = w + n;
            abytes += n;
        }
    } else if (t->status != LIBUSB_TRANSFER_COMPLETED) { if (!aerr) fprintf(stderr, "WARN audio statut %d\n", t->status); aerr++; }
    if (!stop_req && submit(t) < 0) aerr++;
}

static void vfeed(const unsigned char *p, int n) {
    for (int i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (vsync == 3) {
            vsync = 0;
            if (vcode == 0x80 && vpos == 1440) store_vline();
            if (c != 0x80 && vprev == 0x80) {          // fin de trame 1 → une image
                vframes++;
                if (vlines >= VH - 8) publish_frame();
                vlines = 0;
            }
            if (c == 0x80 || c == 0xc0) vprev = c;
            vcode = c; vpos = 0;
            continue;
        }
        if (vcode == 0x80 && vpos < 1440) vcur[vpos] = c;
        if (vpos < 1440) vpos++;
        if (c == 0xff) vsync = 1;
        else if (c == 0x00 && (vsync == 1 || vsync == 2)) vsync++;
        else vsync = 0;
    }
}

static void LIBUSB_CALL on_vtransfer(struct libusb_transfer *t) {
    inflight--;
    if (t->status == LIBUSB_TRANSFER_CANCELLED) { if (!stop_req) vidle[nvidle++] = t; return; }
    if (t->status == LIBUSB_TRANSFER_NO_DEVICE) { unplugged = 1; stop_req = 1; return; }
    if (t->status == LIBUSB_TRANSFER_COMPLETED) { vok++; vbytes += t->actual_length; if (t->actual_length) vfeed(t->buffer, t->actual_length); }
    else { verr++; vstat[t->status & 7]++; if (t->status == LIBUSB_TRANSFER_STALL && !vhalt) vhalt = 1; }
    // Canal bloqué : le transfert attend ; la boucle principale débloque puis relance tout.
    if (vhalt || stop_req) { vidle[nvidle++] = t; return; }
    if (submit(t) < 0) { verr++; vidle[nvidle++] = t; vhalt = 1; }
}

// Windows : sans RAW_IO, WinUSB n'envoie les lectures au contrôleur qu'une par une ; les trous entre
// deux transferts peuvent faire déborder la mémoire du boîtier. À rappeler après chaque changement
// d'alternative (qui remet les réglages du canal à zéro). VGB_RAWIO=0 : désactivé (comparaison).
static void raw_io(int ep, int size, const char *name) {
#ifdef _WIN32
    const char *e = getenv("VGB_RAWIO");
    if (e && !strcmp(e, "0")) { fprintf(stderr, "INFO RAW_IO %s : désactivé\n", name); return; }
    int sup = libusb_endpoint_supports_raw_io(h, ep);
    int max = sup == 1 ? libusb_get_max_raw_io_transfer_size(h, ep) : 0;
    int r = sup == 1 && max >= size ? libusb_endpoint_set_raw_io(h, ep, 1) : LIBUSB_ERROR_NOT_SUPPORTED;
    fprintf(stderr, "INFO RAW_IO %s : %s (pris en charge %d, max %d, transfert %d)\n", name, r == 0 ? "actif" : libusb_error_name(r), sup, max, size);
#else
    (void)ep; (void)size; (void)name;
#endif
}

#ifdef _WIN32
// Registre 0x18 de la puce : flux actifs (0x04 son, 0x08 vidéo, 0x10 VBI). Avec WinUSB,
// libusb_reset_device ne réinitialise pas le boîtier : sans coupure explicite, il reste bloqué
// d'une capture à l'autre.
static int stream_bits(int mask, int on) {
    unsigned char b[4];
    if (libusb_control_transfer(h, 0xc0, 13, 0x0f, 0x18, b, 4, 1000) != 4) return -1;
    b[0] = (unsigned char)(on ? b[0] | mask : b[0] & ~mask);
    return libusb_control_transfer(h, 0x40, 12, 0x0f, 0x18, b, 4, 1000) == 4 ? 0 : -1;
}
#endif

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
    // source SECAM : enlève la sous-porteuse couleur qui brouille le télétexte (voir secam.h)
    if (secam_process(frame, LINES_PER_FIELD * 2, LINE_W)) {
        fprintf(stderr, "SECAM %s\n", sc_on ? "on" : "off");
        fflush(stderr);
        if (sc_force < 0) std_pending = sc_on ? 0xc : 0x4;   // mode auto : l'image suit la source
    }
    if (fwrite(frame, 1, FRAME_BYTES, stdout) != FRAME_BYTES) { write_failed = 1; stop_req = 1; }
    fflush(stdout);
    nframes++;
    reset_frame();
}

// diagnostic : octets VBI reçus et codes de synchro rencontrés (ff 00 00 xx)
static long long vbi_bytes = 0, sync_codes[256];
static const char *xfer_status(int s) {
    static const char *n[] = {"terminé", "erreur", "délai dépassé", "annulé", "bloqué (stall)", "boîtier absent", "débordement"};
    return s >= 0 && s < 7 ? n[s] : "?";
}

static void feed(const unsigned char *p, int n) {
    vbi_bytes += n;
    for (int i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (sync_state == 3) {                 // octet de code après ff 00 00
            sync_state = 0;
            sync_codes[c]++;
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
static void LIBUSB_CALL on_transfer(struct libusb_transfer *t) {
    inflight--;
    switch (t->status) {
    case LIBUSB_TRANSFER_COMPLETED:
        nok++;
        if (t->actual_length) feed(t->buffer, t->actual_length);
        break;
    case LIBUSB_TRANSFER_STALL:
        if (!nstall && !nerr) fprintf(stderr, "WARN VBI : %s\n", xfer_status(t->status));
        nstall++;
        libusb_clear_halt(h, EP_VBI);
        break;
    case LIBUSB_TRANSFER_CANCELLED:
        return;
    case LIBUSB_TRANSFER_NO_DEVICE:
        unplugged = 1; stop_req = 1;
        return;
    default:
        if (!nstall && !nerr) fprintf(stderr, "WARN VBI : %s\n", xfer_status(t->status));
        nerr++;
    }
    if (!stop_req && submit(t) < 0) nerr++;
}

// Rejoue un fichier .seq : enregistrements de 15 octets
// (type, bmRequestType, bRequest, wValue, wIndex, wLength, délai µs, longueur des données) + données.
// Les séquences ont été relevées sur le VGB100 : ses numéros d'interface (2 son, 3 vidéo, 4 VBI,
// 5 HANC) sont traduits vers ceux du boîtier branché.
static int map_if(int i) {
    switch (i) { case 2: return IF_AUD; case 3: return IF_VID; case 4: return IF_VBI; case 5: return IF_HANC; default: return i; }
}

// Repère chaque interface par ses points d'accès (adresses fixées par la puce).
static void find_interfaces(void) {
    struct libusb_config_descriptor *cfg;
    if (libusb_get_active_config_descriptor(libusb_get_device(h), &cfg)) return;
    for (int i = 0; i < cfg->bNumInterfaces; i++)
        for (int a = 0; a < cfg->interface[i].num_altsetting; a++) {
            const struct libusb_interface_descriptor *d = &cfg->interface[i].altsetting[a];
            for (int e = 0; e < d->bNumEndpoints; e++)
                switch (d->endpoint[e].bEndpointAddress) {
                case EP_AUD: IF_AUD = d->bInterfaceNumber; break;
                case EP_VID: IF_VID = d->bInterfaceNumber; break;
                case EP_VBI: IF_VBI = d->bInterfaceNumber; break;
                case 0x86:   IF_HANC = d->bInterfaceNumber; break;
                }
        }
    // description USB complète dans le journal (utile pour un boîtier jamais vu)
    for (int i = 0; i < cfg->bNumInterfaces; i++)
        for (int a = 0; a < cfg->interface[i].num_altsetting; a++) {
            const struct libusb_interface_descriptor *d = &cfg->interface[i].altsetting[a];
            char line[256]; int o = snprintf(line, sizeof line, "INFO USB if %d alt %d :", d->bInterfaceNumber, d->bAlternateSetting);
            static const char *ty[] = {"ctrl", "iso", "bulk", "int"};
            for (int e = 0; e < d->bNumEndpoints && o < (int)sizeof line - 24; e++)
                o += snprintf(line + o, sizeof line - o, " %02x %s %d", d->endpoint[e].bEndpointAddress,
                              ty[d->endpoint[e].bmAttributes & 3], d->endpoint[e].wMaxPacketSize);
            if (!d->bNumEndpoints) snprintf(line + o, sizeof line - o, " -");
            fprintf(stderr, "%s\n", line);
        }
    libusb_free_config_descriptor(cfg);
    fprintf(stderr, "INFO %s interfaces son %d vidéo %d vbi %d\n", dev->key, IF_AUD, IF_VID, IF_VBI);
}

static int std_nib = 0;   // 0 = séquences telles que relevées (PAL)

/* Registres du décodeur vidéo (I2C 0x88) : un octet, lecture puis écriture. */
static int reg_read(int reg) {
    unsigned char b = 0;
    int r = libusb_control_transfer(h, 0xc0, 0x04, 0x8829, reg, &b, 1, 1000);
    return r < 0 ? -1 : b;
}
static int reg_write(int reg, int v) {
    unsigned char b = (unsigned char)v;
    return libusb_control_transfer(h, 0x40, 0x00, 0x8829, reg, &b, 1, 1000) < 0 ? -1 : 0;
}

/* Couleur de l'image : saturation (%), équilibre bleu/rouge (-50…50), teinte (-128…127), appliqués
   par rapport aux valeurs lues au démarrage (0x420 saturation U, 0x421 saturation V, 0x422 teinte). */
static int col_base[3] = {-1, -1, -1};
static int col_sat = 100, col_bal = 0, col_hue = 0, col_pending = 0;
static int clampi(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }
static void color_apply(void) {
    if (col_base[0] < 0) return;
    int u = clampi(col_base[0] * col_sat * (100 + col_bal) / 10000, 0, 255);
    int v = clampi(col_base[1] * col_sat * (100 - col_bal) / 10000, 0, 255);
    int hue = clampi((signed char)col_base[2] + col_hue, -128, 127);
    col_gain[0] = u * 100 / (col_base[0] ? col_base[0] : 1); col_gain[1] = v * 100 / (col_base[1] ? col_base[1] : 1);
    reg_write(0x420, u); reg_write(0x421, v); reg_write(0x422, hue & 0xff);
}
static void color_parse(const char *t) {
    int a, b, c;
    if (sscanf(t, "%d %d %d", &a, &b, &c) == 3) {
        col_sat = clampi(a, 0, 200); col_bal = clampi(b, -50, 50); col_hue = clampi(c, -128, 127);
        col_pending = 1;
    }
}

/* Norme de décodage de l'image, changée en direct en mode auto quand une source SECAM apparaît ou disparaît.
   Le code de norme (0x400, bits 0-3 : 4 PAL, C SECAM) ne suffit pas : comme le pilote Linux (cx25840-core.c,
   set_v4lstd, cx25840_std_setup, input_change), le SECAM demande aussi 0x402 = 0, pas de filtre en peigne (0x47b),
   un autre filtre de couleur (0x47a) et un autre pas de sous-porteuse (0x47c-0x47e). Les valeurs d'origine sont
   gardées pour revenir au PAL. */
#define NSTD 6
static const int std_regs[NSTD] = {0x402, 0x47a, 0x47b, 0x47c, 0x47d, 0x47e};
static const int std_secam[NSTD] = {0x00, 0x80, 0x00, 0x5f, 0x42, 0x0a};
static int std_base[NSTD], std_saved = 0;
static void std_log(const char *when) {
    fprintf(stderr, "INFO décodeur %s : 400=%02x 401=%02x", when, reg_read(0x400) & 0xff, reg_read(0x401) & 0xff);
    for (int k = 0; k < NSTD; k++) fprintf(stderr, " %03x=%02x", std_regs[k], reg_read(std_regs[k]) & 0xff);
    fprintf(stderr, " 49f=%02x\n", reg_read(0x49f) & 0xff);
}
static void std_apply(int nib) {
    int b = reg_read(0x400), c = reg_read(0x401);
    if (b < 0 || c < 0) return;
    std_log("avant");
    if (nib == 0xc && !std_saved) {
        for (int k = 0; k < NSTD; k++) if ((std_base[k] = reg_read(std_regs[k])) < 0) return;
        std_saved = 1;
    }
    if (nib == 0xc) { reg_write(0x401, c ^ 0x20); reg_write(0x401, c); }   // bascule de la coupure couleur (CKILLEN)
    int r = reg_write(0x400, (b & 0xf0) | nib);
    if (std_saved) for (int k = 0; k < NSTD; k++) reg_write(std_regs[k], nib == 0xc ? std_secam[k] : std_base[k]);
    reg_write(0x401, c & ~0x60); reg_write(0x401, c | 0x60);               // relance du gain et de la coupure couleur
    std_log("après");
    img_secam = nib == 0xc;
    veil_n = veil_ok = veil_tries = veil_redo = 0;
    if (r == 0) fprintf(stderr, "VSTD %s\n", nib == 0xc ? "secam" : "pal");
}

/* Voile SECAM (voir veil_check) : aller-retour en PAL, le décodeur se recale au hasard. Il faut rester en PAL
   quelques trames : un aller-retour immédiat passe inaperçu quand les écritures USB s'enchaînent vite (Mac).
   Appelée à chaque tour de la boucle principale ; `now` en secondes. */
static void std_reroll(double now) {
    static double since;
    int b = reg_read(0x400);
    if (b < 0) return;
    if (veil_redo == 1) {
        if ((b & 0x0f) != 0xc) { veil_redo = 0; return; }
        reg_write(0x400, (b & 0xf0) | 4); since = now; veil_redo = 2;
    } else if (now - since >= 0.1) { reg_write(0x400, (b & 0xf0) | 0xc); veil_redo = 0; }
}

/* Commandes de l'application sur l'entrée standard, une par ligne : « C sat équilibre teinte », « q ». */
static char cmd_buf[256];
static int cmd_len = 0;
static void cmd_feed(const char *c, int n) {
    for (int i = 0; i < n; i++) {
        if (c[i] == 'q') stop_req = 1;
        if (c[i] == '\n') {
            cmd_buf[cmd_len] = 0;
            if (cmd_buf[0] == 'C' && cmd_buf[1] == ' ') color_parse(cmd_buf + 2);
            cmd_len = 0;
        } else if (cmd_len < (int)sizeof cmd_buf - 1) cmd_buf[cmd_len++] = c[i];
    }
}

static int replay(const char *dir, const char *name) {
    char path[4096];
    snprintf(path, sizeof path, "%s/%s/%s", dir, dev->key, name);
    FILE *f = fopen(path, "rb");
    if (!f) { snprintf(path, sizeof path, "%s/%s", dir, name); f = fopen(path, "rb"); }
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
        // Norme vidéo choisie : registre 0x400 du décodeur, bits 0-3 (4 = PAL relevé dans les séquences, C = SECAM)
        if (std_nib && kind == 1 && rt == 0x40 && rq == 0x00 && wv == 0x8829 && wi == 0x400 && dl == 4 && (buf[0] & 0x0f) == 4)
            buf[0] = (unsigned char)((buf[0] & 0xf0) | std_nib);
        int r;
        if (kind == 2) r = libusb_set_interface_alt_setting(h, map_if(wi), wv);
        else if (kind == 3 && dl >= 2) {
            // lecture-modification-écriture d'un octet I2C : données = masque, valeur
            unsigned char b = 0;
            r = libusb_control_transfer(h, 0xc0, 0x04, wv, wi, &b, 1, 1000);
            if (r >= 0) { b = (b & ~buf[0]) | (buf[1] & buf[0]); r = libusb_control_transfer(h, 0x40, 0x00, wv, wi, &b, 1, 1000); }
        }
        else r = libusb_control_transfer(h, rt, rq, wv, wi, buf, (rt & 0x80) ? wl : dl, 1000);
        if (r == LIBUSB_ERROR_NO_DEVICE) { unplugged = 1; fclose(f); return -1; }
        if (r < 0) fails++;
        n++;
    }
    fclose(f);
    if (fails) fprintf(stderr, "WARN %s : %d/%d commandes refusées\n", name, fails, n);
    return fails > n / 10 ? -1 : 0;   // tolère quelques refus isolés
}

// « vgbcapture --list » : une ligne « DEV <boîtier> <état> » par boîtier pris en charge branché.
// État : ok (utilisable), nodriver (Windows : pilote WinUSB absent), noperm (Linux : règle udev absente),
// busy (pris par un autre programme), error.
static int list_devices(void) {
    if (libusb_init(NULL)) { fprintf(stderr, "ERR libusb\n"); return 1; }
    libusb_device **list;
    ssize_t n = libusb_get_device_list(NULL, &list);
    for (ssize_t i = 0; i < n; i++) {
        struct libusb_device_descriptor dd;
        if (libusb_get_device_descriptor(list[i], &dd)) continue;
        for (size_t k = 0; k < sizeof devices / sizeof *devices; k++) {
            if (dd.idVendor != devices[k].vid || dd.idProduct != devices[k].pid) continue;
            libusb_device_handle *t = NULL;
            int r = libusb_open(list[i], &t);
            const char *st = r == 0 ? "ok" : r == LIBUSB_ERROR_NOT_SUPPORTED || r == LIBUSB_ERROR_NOT_FOUND ? "nodriver"
                           : r == LIBUSB_ERROR_ACCESS || r == LIBUSB_ERROR_BUSY ? "busy" : "error";
#ifdef __linux__
            if (r == LIBUSB_ERROR_ACCESS) st = "noperm";
            // pilote noyau cx231xx présent : il sera détaché à la capture, inutile de le déranger ici
            if (t && libusb_kernel_driver_active(t, 0) == 1) { libusb_close(t); t = NULL; }
#endif
            if (t) {
                // Windows : l'ouverture peut réussir sans WinUSB sur les interfaces ; on vérifie en en réservant une
                // (toutes les interfaces : l'une peut passer par le pilote HID de Windows alors que les autres n'ont pas WinUSB)
                int nif = 1;
                struct libusb_config_descriptor *cfg;
                if (libusb_get_active_config_descriptor(list[i], &cfg) == 0) { nif = cfg->bNumInterfaces; libusb_free_config_descriptor(cfg); }
                for (int f = 0; f < nif; f++) {
                    int c = libusb_claim_interface(t, f);
                    if (c == 0) { libusb_release_interface(t, f); continue; }
#ifdef _WIN32
                    if (c == LIBUSB_ERROR_NOT_SUPPORTED || c == LIBUSB_ERROR_NOT_FOUND || c == LIBUSB_ERROR_ACCESS) { st = "nodriver"; break; }
#else
                    if (c == LIBUSB_ERROR_NOT_SUPPORTED || c == LIBUSB_ERROR_NOT_FOUND) { st = "nodriver"; break; }
#endif
                    if (c == LIBUSB_ERROR_BUSY || c == LIBUSB_ERROR_ACCESS) { st = "busy"; break; }
                }
                libusb_close(t);
            }
            printf("DEV %s %s %d\n", devices[k].key, st, libusb_get_device_speed(list[i]));
        }
    }
    if (n >= 0) libusb_free_device_list(list, 1);
    fflush(stdout);
    libusb_exit(NULL);
    return 0;
}

int main(int argc, char **argv) {
    if (argc > 1 && !strcmp(argv[1], "--list")) return list_devices();
    if (argc < 3) { fprintf(stderr, "usage: %s <dossier seq> <entrée 0|1> [durée s] [fichier aperçu vidéo]\n", argv[0]); return 64; }
    if (argc > 4 && argv[4][0]) pv_path = argv[4];
    const char *want = argc > 5 && argv[5][0] ? argv[5] : NULL;
    const char *dir = argv[1];
    int input = atoi(argv[2]) ? 1 : 0;
    double duration = argc > 3 ? atof(argv[3]) : 0;
    // Norme de la source (variable VGB_STD) : auto (PAL, filtre SECAM du télétexte si détecté), pal, secam
    const char *std = getenv("VGB_STD");
    if (std && !strcmp(std, "pal"))   { std_nib = 0x4; sc_force = 0; fprintf(stderr, "STD pal\n"); }
    if (std && !strcmp(std, "secam")) { std_nib = 0xc; sc_force = 1; fprintf(stderr, "STD secam\n"); }
    if (getenv("VGB_COLOR")) { color_parse(getenv("VGB_COLOR")); col_pending = 0; }
#ifdef _WIN32
    _setmode(_fileno(stdout), _O_BINARY);           // images VBI brutes : pas de conversion de fin de ligne
    HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
#else
    pid_t parent = getppid();
#endif

#ifdef _WIN32
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
#else
    struct sigaction sa = {0};
    sa.sa_handler = on_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
#endif
    setvbuf(stderr, NULL, _IOLBF, 0);
    reset_frame();

    if (libusb_init(NULL)) { fprintf(stderr, "ERR libusb\n"); return 1; }
    for (size_t i = 0; i < sizeof devices / sizeof *devices && !h; i++) {
        if (want && strcmp(want, devices[i].key)) continue;
        h = libusb_open_device_with_vid_pid(NULL, devices[i].vid, devices[i].pid);
        if (h) dev = &devices[i];
    }
    if (!h) {
#ifdef __linux__
        // présent mais inaccessible : droits USB manquants (règle udev)
        libusb_device **l; ssize_t n = libusb_get_device_list(NULL, &l); int seen = 0;
        for (ssize_t i = 0; i < n; i++) {
            struct libusb_device_descriptor dd;
            if (libusb_get_device_descriptor(l[i], &dd)) continue;
            for (size_t k = 0; k < sizeof devices / sizeof *devices; k++)
                if (dd.idVendor == devices[k].vid && dd.idProduct == devices[k].pid && (!want || !strcmp(want, devices[k].key))) seen = 1;
        }
        if (n >= 0) libusb_free_device_list(l, 1);
        if (seen) { fprintf(stderr, "ERR noperm\n"); libusb_exit(NULL); return 5; }
#endif
        fprintf(stderr, "ERR nodevice\n"); libusb_exit(NULL); return 2;
    }
    // Remise à zéro USB : repart d'un boîtier dans l'état « juste branché » (sinon les réglages
    // d'une capture précédente, en S-Vidéo par exemple, dégradent le flux).
    {
        int r = libusb_reset_device(h);
        if (r == LIBUSB_ERROR_NOT_FOUND || r == LIBUSB_ERROR_NO_DEVICE) {
            libusb_close(h); h = NULL;
            for (int k = 0; k < 40 && !h && !stop_req; k++) { usleep(200000); h = libusb_open_device_with_vid_pid(NULL, dev->vid, dev->pid); }
            if (!h) { fprintf(stderr, "ERR nodevice\n"); libusb_exit(NULL); return 2; }
        }
    }
#ifdef __linux__
    libusb_set_auto_detach_kernel_driver(h, 1);   // écarte le pilote noyau cx231xx le temps de la capture
#endif
    find_interfaces();
    int nif = 6;
    {
        struct libusb_config_descriptor *cfg;
        if (libusb_get_active_config_descriptor(libusb_get_device(h), &cfg) == 0) { nif = cfg->bNumInterfaces; libusb_free_config_descriptor(cfg); }
    }
    int claimed = 0;
    for (int i = 0; i < nif; i++) {
        int c = libusb_claim_interface(h, i);
        if (c) {
#ifdef _WIN32
            int nodrv = c == LIBUSB_ERROR_NOT_SUPPORTED || c == LIBUSB_ERROR_NOT_FOUND || c == LIBUSB_ERROR_ACCESS;
#else
            int nodrv = c == LIBUSB_ERROR_NOT_SUPPORTED || c == LIBUSB_ERROR_NOT_FOUND;
#endif
            fprintf(stderr, "INFO interface %d : %s\n", i, libusb_error_name(c));
            fprintf(stderr, nodrv ? "ERR nodriver\n" : "ERR busy\n");
            for (int j = 0; j < claimed; j++) libusb_release_interface(h, j);
            libusb_close(h); libusb_exit(NULL); return 4;
        }
        claimed++;
    }

#ifdef _WIN32
    if (stream_bits(0x1c, 0)) fprintf(stderr, "WARN arrêt du flux précédent refusé\n");
#endif

    int rc = 0;
    char inname[32];
    snprintf(inname, sizeof inname, "input%d.seq", input);
    if (dev->early_alt) {
        // (le pilote Linux demande aussi VANC alt 1, mais l'ignore pour ce boîtier : no_alt_vanc.
        //  L'alternative 1 de l'interface VBI n'a pas l'entrée 0x85 → plus aucun VBI sous Windows.)
        libusb_set_interface_alt_setting(h, IF_VID, 3);
    }
    // Réglages vidéo AVANT la sélection d'entrée : ils réécrivent l'aiguillage en composite.
    if (replay(dir, "probe.seq") || (pv_path && replay(dir, "video.seq")) || replay(dir, inname)) {
        fprintf(stderr, unplugged ? "ERR unplugged\n" : "ERR init\n");
        rc = unplugged ? 5 : 3;
        goto out;
    }

    struct libusb_transfer *vx[NVX];
    int nvx = 0;
    if (pv_path && shm_open_file() < 0) { fprintf(stderr, "WARN aperçu indisponible\n"); pv_path = NULL; }
    if (pv_path) {
        libusb_set_interface_alt_setting(h, IF_VID, 0);      // alt 0 = transfert « bulk » de la vidéo
#ifdef _WIN32
        libusb_clear_halt(h, EP_VID);
#endif
        raw_io(EP_VID, VXSIZE, "vidéo");
        for (; nvx < NVX; nvx++) {
            vx[nvx] = libusb_alloc_transfer(0);
            libusb_fill_bulk_transfer(vx[nvx], h, EP_VID, malloc(VXSIZE), VXSIZE, on_vtransfer, NULL, 0);
            if (submit(vx[nvx]) < 0) verr++;
        }
    }
    libusb_set_interface_alt_setting(h, IF_VBI, 0);           // alt 0 = entrée VBI 0x85 (bulk)
#ifdef _WIN32
    libusb_clear_halt(h, EP_VBI);
#endif
    raw_io(EP_VBI, XSIZE, "VBI");
    struct libusb_transfer *xf[NXFER];
    for (int i = 0; i < NXFER; i++) {
        xf[i] = libusb_alloc_transfer(0);
        libusb_fill_bulk_transfer(xf[i], h, EP_VBI, malloc(XSIZE), XSIZE, on_transfer, NULL, 0);
        int r = submit(xf[i]);
        if (r < 0) { if (!nerr) fprintf(stderr, "WARN VBI : %s\n", libusb_error_name(r)); nerr++; }
    }
    struct libusb_transfer *ax[NAX];
    int nax = 0;
    if (pv_path && libusb_set_interface_alt_setting(h, IF_AUD, 1) == 0) {
        // taille de paquet de l'alternative 1 (libusb lit celle de l'alternative 0 : 512, en bulk)
        int mps = 28;
        struct libusb_config_descriptor *cfg;
        if (libusb_get_active_config_descriptor(libusb_get_device(h), &cfg) == 0) {
            if (cfg->bNumInterfaces > IF_AUD && cfg->interface[IF_AUD].num_altsetting > 1) {
                const struct libusb_interface_descriptor *alt = &cfg->interface[IF_AUD].altsetting[1];
                for (int e = 0; e < alt->bNumEndpoints; e++)
                    if (alt->endpoint[e].bEndpointAddress == EP_AUD) mps = alt->endpoint[e].wMaxPacketSize & 0x7ff;
            }
            libusb_free_config_descriptor(cfg);
        }
        for (; nax < NAX; nax++) {
            ax[nax] = libusb_alloc_transfer(AXPKTS);
            libusb_fill_iso_transfer(ax[nax], h, EP_AUD, malloc(mps * AXPKTS), mps * AXPKTS, AXPKTS, on_atransfer, NULL, 0);
            libusb_set_iso_packet_lengths(ax[nax], mps);
            int r = submit(ax[nax]);
            if (r < 0) { aerr++; if (nax == 0) fprintf(stderr, "WARN audio : %s (mps %d)\n", libusb_error_name(r), mps); }
        }
    }
    if (replay(dir, pv_path ? (nax ? "startav.seq" : "startv.seq") : "start.seq")) { fprintf(stderr, "ERR start\n"); stop_req = 1; rc = 3; }
    else {
        for (int k = 0; k < 3; k++) col_base[k] = reg_read(0x420 + k);
        if (std_nib == 0xc) std_pending = 0xc;   // SECAM choisi : réglages complets, pas seulement le code de norme
        if (col_base[0] < 0 || col_base[1] < 0 || col_base[2] < 0) col_base[0] = -1;
        else {
            fprintf(stderr, "COLOR %d %d %d\n", col_base[0], col_base[1], col_base[2]);
            if (col_sat != 100 || col_bal || col_hue) color_apply();
        }
        fprintf(stderr, "READY\n");
    }
#ifndef _WIN32
    { int fl = fcntl(0, F_GETFL); if (fl >= 0) fcntl(0, F_SETFL, fl | O_NONBLOCK); }
#endif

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
            fprintf(stderr, "STAT %lld %lld %lld %lld %lld %lld %lld %lld\n", nframes, nok, nerr, nstall, vframes, verr, abytes, aerr);
#ifndef _WIN32
            if (getppid() != parent) stop_req = 1;     // l'application a disparu : on libère le boîtier
#endif
        }
        if (duration > 0 && el >= duration) stop_req = 1;
#ifndef _WIN32
        { char c[256]; ssize_t got = read(0, c, sizeof c); if (got > 0) cmd_feed(c, (int)got); }
#endif
        if (col_pending) { col_pending = 0; color_apply(); }
        if (veil_redo) std_reroll(el);
        if (std_pending) { int nib = std_pending; std_pending = 0; std_apply(nib); }
#ifdef _WIN32
        // commande d'arrêt de l'application, ou application disparue (tube d'entrée fermé)
        {
            DWORD avail = 0;
            if (GetFileType(in) == FILE_TYPE_PIPE) {
                if (!PeekNamedPipe(in, NULL, 0, NULL, &avail, NULL)) stop_req = 1;
                else if (avail) {
                    char c[256]; DWORD got = 0;
                    if (ReadFile(in, c, avail < sizeof c ? avail : sizeof c, &got, NULL)) cmd_feed(c, (int)got);
                }
            }
        }
#endif
#ifdef _WIN32
        // Vidéo bloquée : récupère tous les transferts, coupe le flux, débloque, puis repart.
        if (vhalt && !stop_req) {
            if (vhalt == 1) { vhalt = 2; for (int i = 0; i < nvx; i++) libusb_cancel_transfer(vx[i]); }
            if (nvidle == nvx) {
                vhalts++;
                stream_bits(0x08, 0);
                libusb_clear_halt(h, EP_VID);
                vsync = vcode = vpos = vlines = vprev = 0;
                vhalt = 0;
                int n = nvidle; nvidle = 0;
                for (int i = 0; i < n; i++) if (submit(vidle[i]) < 0) { verr++; vidle[nvidle++] = vidle[i]; }
                if (nvidle) vhalt = 1;
                stream_bits(0x08, 1);
            }
        }
#else
        if (vhalt && !stop_req) {
            vhalt = 0; vhalts++;
            libusb_clear_halt(h, EP_VID);
            int n = nvidle; nvidle = 0;
            for (int i = 0; i < n; i++) if (submit(vidle[i]) < 0) { verr++; vidle[nvidle++] = vidle[i]; }
        }
#endif
    }

    // Arrêt : annule les transferts, attend leur retour, coupe le flux.
    for (int i = 0; i < NXFER; i++) libusb_cancel_transfer(xf[i]);
    for (int i = 0; i < nvx; i++) libusb_cancel_transfer(vx[i]);
    for (int i = 0; i < nax; i++) libusb_cancel_transfer(ax[i]);
    {
        struct timespec c0, c; clock_gettime(CLOCK_MONOTONIC, &c0);
        do {
            struct timeval tv = {0, 50000};
            libusb_handle_events_timeout(NULL, &tv);
            clock_gettime(CLOCK_MONOTONIC, &c);
        } while (inflight > 0 && c.tv_sec - c0.tv_sec < 3);
        if (inflight > 0) fprintf(stderr, "WARN %d transferts non rendus à l'arrêt\n", inflight);
    }
#ifdef _WIN32
    if (!unplugged) stream_bits(0x1c, 0);
#endif
    if (!unplugged) libusb_set_interface_alt_setting(h, IF_VBI, 0);
    if (!unplugged && nax) libusb_set_interface_alt_setting(h, IF_AUD, 0);
    if (!inflight) for (int i = 0; i < NXFER; i++) { free(xf[i]->buffer); libusb_free_transfer(xf[i]); }
    if (!inflight) for (int i = 0; i < nvx; i++) { free(vx[i]->buffer); libusb_free_transfer(vx[i]); }
    if (!inflight) for (int i = 0; i < nax; i++) { free(ax[i]->buffer); libusb_free_transfer(ax[i]); }
#ifdef _WIN32
    if (shm) { hdr->magic = 0; UnmapViewOfFile(shm); shm = NULL; }
    if (shm_map) CloseHandle(shm_map);
    if (shm_file != INVALID_HANDLE_VALUE) CloseHandle(shm_file);
    if (pv_path) DeleteFileA(pv_path);
#else
    if (shm) { hdr->magic = 0; munmap(shm, SHM_SIZE); shm = NULL; }
    if (pv_path) unlink(pv_path);
#endif
    if (unplugged) { fprintf(stderr, "ERR unplugged\n"); rc = 5; }
    else if (write_failed) { fprintf(stderr, "ERR write %s\n", strerror(errno)); rc = 6; }
    {
        // bilan : où le flux s'est arrêté (rien reçu, reçu sans synchro, synchro inconnue…)
        char codes[160] = ""; int o = 0;
        for (int k = 0; k < 6; k++) {
            int best = -1;
            for (int c = 0; c < 256; c++) if (sync_codes[c] && (best < 0 || sync_codes[c] > sync_codes[best])) best = c;
            if (best < 0) break;
            o += snprintf(codes + o, sizeof codes - o, " %02x×%lld", best, sync_codes[best]);
            sync_codes[best] = 0;
        }
        fprintf(stderr, "INFO bilan VBI : %lld transferts ok, %lld erreurs, %lld stalls, %lld octets, %lld images ; codes ff0000xx :%s\n",
                nok, nerr, nstall, vbi_bytes, nframes, o ? codes : " aucun");
        fprintf(stderr, "INFO bilan vidéo : %lld images, %lld erreurs, %lld reprises ; son : %lld octets, %lld erreurs\n",
                vframes, verr, vhalts, abytes, aerr);
        fprintf(stderr, "INFO bilan vidéo détail : %lld octets ; erreur %lld, délai %lld, stall %lld, débordement %lld\n",
                vbytes, vstat[1], vstat[2], vstat[4], vstat[6]);
    }
    fprintf(stderr, "END %lld\n", nframes);

out:
    for (int i = 0; i < claimed; i++) libusb_release_interface(h, i);
    libusb_close(h);
    libusb_exit(NULL);
    return rc;
}
