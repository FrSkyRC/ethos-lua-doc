/*
 * MSP over S.Port, controller side.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 */
#include "sport_msp.h"

#define SPORT_START      0x7E
#define SPORT_STUFF      0x7D
#define SPORT_STUFF_XOR  0x20

#define PHYS_MSP_REQUEST 0x0D /* frames carrying the radio's requests */
#define PHYS_CONTROLLER  0x1B /* the physical ID this controller answers on */

#define PRIM_MSP_REQUEST 0x30
#define PRIM_MSP_REPLY   0x32

enum { WAIT_START, WAIT_PHYS, READ_FRAME };

/* D7 of a frame: 0xFF minus the add-with-carry sum of D0..D6. */
static uint8_t sport_checksum(const uint8_t *p, uint8_t n)
{
    uint16_t sum = 0;
    for (uint8_t i = 0; i < n; i++) {
        sum += p[i];
        sum += sum >> 8;
        sum &= 0xFF;
    }
    return (uint8_t)(0xFF - sum);
}

void sport_msp_init(sport_msp_t *s, msp_tlm_t *msp, sport_write_t write)
{
    s->msp = msp;
    s->write = write;
    s->state = WAIT_START;
}

/* Answers a poll of PHYS_CONTROLLER. */
static void answer_poll(sport_msp_t *s)
{
    uint8_t chunk[6] = { 0 };
    if (msp_tlm_next_chunk(s->msp, chunk, sizeof(chunk)) == 0) {
        /* No MSP reply pending: send your sensor data (PRIM 0x10) here, or nothing. */
        return;
    }

    uint8_t frame[8] = { PRIM_MSP_REPLY, chunk[0], chunk[1], chunk[2], chunk[3], chunk[4], chunk[5] };
    frame[7] = sport_checksum(frame, 7);

    uint8_t out[16]; /* every byte may need stuffing */
    uint8_t n = 0;
    for (uint8_t i = 0; i < 8; i++) {
        if (frame[i] == SPORT_START || frame[i] == SPORT_STUFF) {
            out[n++] = SPORT_STUFF;
            out[n++] = frame[i] ^ SPORT_STUFF_XOR;
        } else {
            out[n++] = frame[i];
        }
    }
    s->write(out, n);
}

void sport_msp_byte(sport_msp_t *s, uint8_t b)
{
    if (b == SPORT_START) {
        s->state = WAIT_PHYS;
        return;
    }

    switch (s->state) {
    case WAIT_PHYS:
        /* 0x0D and 0x1B have no parity bits set, so the byte on the wire is the ID. */
        if (b == PHYS_CONTROLLER) {
            s->state = WAIT_START;
            answer_poll(s);
        } else if (b == PHYS_MSP_REQUEST) {
            s->state = READ_FRAME;
            s->n = 0;
            s->unstuff_next = false;
        } else {
            s->state = WAIT_START; /* another device's slot */
        }
        break;

    case READ_FRAME:
        if (b == SPORT_STUFF) {
            s->unstuff_next = true;
            break;
        }
        if (s->unstuff_next) {
            b ^= SPORT_STUFF_XOR;
            s->unstuff_next = false;
        }
        s->frame[s->n++] = b;
        if (s->n == 8) {
            s->state = WAIT_START;
            if (s->frame[7] == sport_checksum(s->frame, 7) && s->frame[0] == PRIM_MSP_REQUEST) {
                /* D1..D6: App-ID (2 bytes) and value (4 bytes) carry the 6-byte chunk */
                msp_tlm_receive(s->msp, &s->frame[1], 6);
            }
        }
        break;

    default:
        break;
    }
}
