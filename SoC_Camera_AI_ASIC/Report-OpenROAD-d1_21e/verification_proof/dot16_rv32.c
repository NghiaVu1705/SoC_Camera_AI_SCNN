int dot16_sw_scalar(const signed char *a, const signed char *w) {
    int acc = 0;
    for (int k = 0; k < 16; k++) {
        acc += (int)a[k] * (int)w[k];
    }
    return acc;
}
