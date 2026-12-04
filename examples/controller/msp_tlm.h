/*
 * MSP over telemetry, controller side.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 *
 * Transport-agnostic: the S.Port and CRSF glue feed request chunks in and
 * take reply chunks out. A chunk is a status byte followed by data:
 *
 *   status bits 0-3  sequence number, +1 per chunk
 *          bit  4    first chunk of a message
 *          bits 5-6  MSP version (2 here)
 *          bit  7    error (replies only)
 *
 * The first chunk then carries the MSPv2 header: flags, command (16 bit LE),
 * payload size (16 bit LE). The payload follows, split over as many chunks
 * as it needs. There is no MSP checksum: the telemetry frame has its own.
 */
#ifndef MSP_TLM_H
#define MSP_TLM_H

#include <stdbool.h>
#include <stdint.h>

#define MSP_TLM_MAX_REQUEST 64
#define MSP_TLM_MAX_REPLY   256

/* Handles one complete request. Writes the reply payload to reply[] (at most
 * reply_max bytes) and returns its length, or -1 to send an error reply. */
typedef int (*msp_tlm_handler_t)(uint16_t cmd, const uint8_t *req, uint16_t req_len,
                                 uint8_t *reply, uint16_t reply_max);

typedef struct {
    msp_tlm_handler_t handler;

    /* request being received */
    uint8_t  req[MSP_TLM_MAX_REQUEST];
    uint16_t req_cmd, req_size, req_len;
    uint8_t  req_seq;
    bool     req_started;

    /* reply being sent */
    uint8_t  reply[MSP_TLM_MAX_REPLY];
    uint16_t reply_cmd, reply_size, reply_pos;
    uint8_t  reply_seq;
    bool     reply_pending, reply_header_sent, reply_error;
} msp_tlm_t;

void msp_tlm_init(msp_tlm_t *m, msp_tlm_handler_t handler);

/* Feeds one received request chunk (status byte first). When it completes a
 * request, the handler runs and a reply becomes pending. */
void msp_tlm_receive(msp_tlm_t *m, const uint8_t *chunk, uint8_t len);

static inline bool msp_tlm_reply_pending(const msp_tlm_t *m) { return m->reply_pending; }

/* Writes the next reply chunk to out[] (max >= 6 bytes) and returns its
 * length, or 0 when no reply is pending. */
uint8_t msp_tlm_next_chunk(msp_tlm_t *m, uint8_t *out, uint8_t max);

#endif
