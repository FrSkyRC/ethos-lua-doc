/*
 * MSP over CRSF, controller side.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 */
#include "crsf_msp.h"

#define CRSF_SYNC          0xC8
#define CRSF_ADDR_FC       0xC8
#define CRSF_ADDR_RADIO    0xEA
#define CRSF_MSP_REQ       0x7A
#define CRSF_MSP_RESP      0x7B
#define CRSF_MSP_WRITE     0x7C
#define CRSF_MSP_CHUNK_MAX 58

/* CRC-8/DVB-S2 (polynomial 0xD5) over type and payload. */
static uint8_t crsf_crc8(const uint8_t *p, uint8_t n)
{
    uint8_t crc = 0;
    for (uint8_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (uint8_t bit = 0; bit < 8; bit++) {
            crc = (crc & 0x80) ? (uint8_t)((crc << 1) ^ 0xD5) : (uint8_t)(crc << 1);
        }
    }
    return crc;
}

void crsf_msp_init(crsf_msp_t *c, msp_tlm_t *msp)
{
    c->msp = msp;
    c->reply_to = CRSF_ADDR_RADIO;
}

void crsf_msp_frame(crsf_msp_t *c, const uint8_t *frame, uint8_t len)
{
    if (len < 7) {
        return;
    }
    const uint8_t type = frame[2];
    if ((type != CRSF_MSP_REQ && type != CRSF_MSP_WRITE) || frame[3] != CRSF_ADDR_FC) {
        return;
    }
    c->reply_to = frame[4];
    /* frame[1] counts type, the two addresses, the chunk and the CRC */
    msp_tlm_receive(c->msp, &frame[5], (uint8_t)(frame[1] - 4));
}

uint8_t crsf_msp_poll(crsf_msp_t *c, uint8_t *out)
{
    const uint8_t n = msp_tlm_next_chunk(c->msp, &out[5], CRSF_MSP_CHUNK_MAX);
    if (n == 0) {
        return 0;
    }
    out[0] = CRSF_SYNC;
    out[1] = (uint8_t)(n + 4); /* type + destination + origin + chunk + CRC */
    out[2] = CRSF_MSP_RESP;
    out[3] = c->reply_to;
    out[4] = CRSF_ADDR_FC;
    out[5 + n] = crsf_crc8(&out[2], (uint8_t)(n + 3));
    return (uint8_t)(n + 6);
}
