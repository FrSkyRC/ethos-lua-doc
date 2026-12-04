/*
 * Test driver: runs the controller code on wire bytes read from stdin, for
 * interop.lua. One line in, one line out:
 *   "S <hex>"  bytes on the S.Port line; prints the bytes the controller sent
 *   "C <hex>"  a CRSF frame to the controller (or none), then a telemetry
 *              slot; prints the frame the controller sent in that slot
 */
#include <stdio.h>
#include <string.h>

#include "../crsf_msp.h"
#include "../msp_tlm.h"
#include "../sport_msp.h"

int example_msp_handler(uint16_t cmd, const uint8_t *req, uint16_t req_len, uint8_t *reply, uint16_t reply_max);

/* Adds a long reply (command 77, 100 bytes) to the example commands. */
static int test_handler(uint16_t cmd, const uint8_t *req, uint16_t req_len, uint8_t *reply, uint16_t reply_max)
{
    if (cmd == 77) {
        for (int i = 0; i < 100; i++) {
            reply[i] = (uint8_t)(i + 1);
        }
        return 100;
    }
    return example_msp_handler(cmd, req, req_len, reply, reply_max);
}

static uint8_t out[256];
static int out_len;

static void sport_write(const uint8_t *data, uint8_t len)
{
    memcpy(out + out_len, data, len);
    out_len += len;
}

static int parse_hex(const char *s, uint8_t *buf)
{
    int n = 0;
    unsigned v;
    while (sscanf(s, "%2x", &v) == 1) {
        buf[n++] = (uint8_t)v;
        s += 2;
    }
    return n;
}

int main(void)
{
    static msp_tlm_t msp;
    static sport_msp_t sport;
    static crsf_msp_t crsf;
    char line[1024];
    uint8_t in[512];

    msp_tlm_init(&msp, test_handler);
    sport_msp_init(&sport, &msp, sport_write);
    crsf_msp_init(&crsf, &msp);

    while (fgets(line, sizeof(line), stdin)) {
        line[strcspn(line, "\r\n")] = 0;
        const int n = parse_hex(line + 2, in);
        out_len = 0;
        if (line[0] == 'S') {
            for (int i = 0; i < n; i++) {
                sport_msp_byte(&sport, in[i]);
            }
        } else if (line[0] == 'C') {
            if (n > 0) {
                crsf_msp_frame(&crsf, in, (uint8_t)n);
            }
            out_len = crsf_msp_poll(&crsf, out);
        }
        for (int i = 0; i < out_len; i++) {
            printf("%02X", out[i]);
        }
        printf("\n");
        fflush(stdout);
    }
    return 0;
}
