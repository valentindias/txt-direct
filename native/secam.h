// Filtre anti-sous-porteuse SECAM pour les lignes VBI (télétexte).
// En SECAM, la couleur est une porteuse modulée en fréquence (4,25 / 4,41 MHz) présente en continu,
// y compris sur les lignes du télétexte, où elle brouille les données (6,9375 Mbit/s, l'essentiel du
// signal sous 3,5 MHz). Quand elle est détectée, un passe-bas à 4 MHz (63 points à 27 MHz) l'enlève.
// Détection : énergie entre 4 et 5 MHz / énergie sous 4 MHz, sur les lignes VBI de chaque image
// (~0,01–0,03 en PAL, 0,10–1,8 en SECAM), et énergie 4–5 MHz nettement au-dessus de celle > 5 MHz
// (sinon c'est du bruit large bande : bande vierge, défilement). Décision à la majorité sur les 25 dernières images, avec
// hystérésis (activation à 15/25, désactivation à 5/25). Sans porteuse, rien n'est modifié.
// Plancher SC_MIN_RMS : sur des lignes VBI vides (sans télétexte), les rapports ci-dessus ne veulent rien dire,
// le bruit résiduel (0,5 à 1 niveau) suffisait à annoncer du SECAM avec une source PAL.
#ifndef SECAM_H
#define SECAM_H
#include <string.h>
#include <stdio.h>

#define SC_TAPS 63
#define SC_HALF 31
#define SC_MIN_RMS 2.0   // amplitude efficace minimale entre 4 et 5 MHz, en niveaux sur 255
static const int sc_coef[SC_HALF + 1] = {   // coefficients ×16384, symétriques (centre = dernier)
    0, 0, 1, 1, 0, -4, -7, -4, 9, 22, 19, -9, -47, -56, -10, 75, 125, 70, -86, -228, -204, 39,
    354, 455, 139, -479, -937, -670, 572, 2456, 4166, 4860 };
static const int sc_coef5[SC_HALF + 1] = {   // passe-bas 5 MHz, pour la détection
    0, 0, 0, 1, 0, -5, -6, 4, 16, 10, -19, -38, -6, 56, 66, -24, -125, -86, 105, 228, 65, -272, -354, 58, 579, 479, -421, -1216, -572, 1865, 4769, 6070 };

static int sc_on = 0, sc_hist[25], sc_hpos = 0, sc_hcount = 0;
static long long sc_frames_on = 0;

static void sc_lowpass_c(const int *coef, const unsigned char *in, int *out, int w) {
    for (int i = 0; i < w; i++) {
        long acc = (long)coef[SC_HALF] * in[i];
        for (int k = 1; k <= SC_HALF; k++) {
            int a = i - k, b = i + k;
            if (a < 0) a = 0;
            if (b >= w) b = w - 1;
            acc += (long)coef[SC_HALF - k] * (in[a] + in[b]);
        }
        out[i] = (int)((acc + 8192) >> 14);
    }
}

// Traite une image VBI (nlines lignes de w octets) en place. Renvoie 1 si l'état a changé.
static int sc_force = -1;   // norme choisie dans l'app : -1 détection auto, 0 PAL (jamais de filtre), 1 SECAM (toujours)

static int secam_process(unsigned char *frame, int nlines, int w) {
    static int lo[2048], lo5[2048];
    if (sc_force == 0) { sc_on = 0; return 0; }
    if (sc_force == 1) sc_on = 1;
    double eband = 0, elo = 0, etop = 0;
    for (int l = 0; l < nlines; l++) {
        unsigned char *p = frame + (size_t)l * w;
        sc_lowpass_c(sc_coef, p, lo, w);
        sc_lowpass_c(sc_coef5, p, lo5, w);
        double m = 0;
        for (int i = 100; i < w - 140; i++) m += lo[i];
        m /= (w - 240);
        for (int i = 100; i < w - 140; i++) {
            double a = lo[i] - m, b = lo5[i] - lo[i], c = p[i] - lo5[i];
            elo += a * a; eband += b * b; etop += c * c;
        }
        if (sc_on) for (int i = 0; i < w; i++) p[i] = (unsigned char)(lo[i] < 0 ? 0 : lo[i] > 255 ? 255 : lo[i]);
    }
    // porteuse : forte entre 4 et 5 MHz, et bien plus forte qu'au-dessus de 5 MHz (le bruit, lui, est étalé)
    double floor_e = SC_MIN_RMS * SC_MIN_RMS * nlines * (w - 240);
    int hit = elo > 0 && eband > floor_e && eband > 0.06 * elo && eband > 1 * etop;
    sc_hcount += hit - sc_hist[sc_hpos];
    sc_hist[sc_hpos] = hit;
    sc_hpos = (sc_hpos + 1) % 25;
    if (sc_on) sc_frames_on++;
    if (sc_force >= 0) return 0;
    if (!sc_on && sc_hcount >= 15) { sc_on = 1; return 1; }
    if (sc_on && sc_hcount <= 5) { sc_on = 0; return 1; }
    return 0;
}
#endif
