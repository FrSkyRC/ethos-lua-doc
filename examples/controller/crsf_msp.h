/*
 * MSP over CRSF, controller side.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 *
 * Requests arrive as CRSF frames of type 0x7A (read) or 0x7C (write) with an
 * extended header: destination 0xC8 (flight controller), origin 0xEA (radio).
 * Replies go back as type 0x7B, up to 58 chunk bytes per frame.
 */
#ifndef CRSF_MSP_H
#define CRSF_MSP_H

#include <stdint.h>

#include "msp_tlm.h"

#define CRSF_MSP_FRAME_MAX 64 /* sync + length + type + 2 addresses + 58 chunk bytes + CRC */

typedef struct {
    msp_tlm_t *msp;
    uint8_t    reply_to; /* origin address of the last request */
} crsf_msp_t;

void crsf_msp_init(crsf_msp_t *c, msp_tlm_t *msp);

/* Call for each complete, CRC-checked frame from your CRSF parser:
 * frame[0] sync/address, frame[1] length, frame[2] type, ..., CRC last. */
void crsf_msp_frame(crsf_msp_t *c, const uint8_t *frame, uint8_t len);

/* Call when your CRSF telemetry schedule has a slot. Builds the next reply
 * frame into out[CRSF_MSP_FRAME_MAX] and returns its length, or 0 when no
 * reply is pending (send your other telemetry in that slot instead). */
uint8_t crsf_msp_poll(crsf_msp_t *c, uint8_t *out);

#endif
