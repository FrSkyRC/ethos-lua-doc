/*
 * MSP over telemetry, controller side: request reassembly and reply chunking.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 */
#include <string.h>

#include "msp_tlm.h"

#define STATUS_SEQ_MASK      0x0F
#define STATUS_START         0x10
#define STATUS_VERSION_SHIFT 5
#define STATUS_ERROR         0x80
#define MSP_VERSION          2
#define MSPV2_HEADER_LEN     5 /* flags, cmd lo, cmd hi, size lo, size hi */

void msp_tlm_init(msp_tlm_t *m, msp_tlm_handler_t handler)
{
    memset(m, 0, sizeof(*m));
    m->handler = handler;
}

/* Arms a reply. A new reply replaces one still being sent: the radio has
 * moved on to another request. len < 0 makes it an error reply. */
static void start_reply(msp_tlm_t *m, uint16_t cmd, int len)
{
    m->reply_cmd = cmd;
    m->reply_error = len < 0;
    if (m->reply_error) {
        m->reply[0] = 1; /* error code: the radio only looks at the error bit */
        m->reply_size = 1;
    } else {
        m->reply_size = (uint16_t)len;
    }
    m->reply_pos = 0;
    m->reply_header_sent = false;
    m->reply_pending = true;
}

void msp_tlm_receive(msp_tlm_t *m, const uint8_t *chunk, uint8_t len)
{
    if (len < 2) {
        return;
    }
    const uint8_t status = chunk[0];
    const uint8_t seq = status & STATUS_SEQ_MASK;
    const uint8_t *p = chunk + 1;
    uint8_t n = len - 1;

    if (status & STATUS_START) {
        if (((status >> STATUS_VERSION_SHIFT) & 0x03) != MSP_VERSION || n < MSPV2_HEADER_LEN) {
            m->req_started = false;
            start_reply(m, 0, -1); /* a version we don't speak */
            return;
        }
        m->req_cmd = (uint16_t)(p[1] | p[2] << 8); /* p[0] is the MSPv2 flags byte */
        m->req_size = (uint16_t)(p[3] | p[4] << 8);
        if (m->req_size > MSP_TLM_MAX_REQUEST) {
            m->req_started = false;
            start_reply(m, m->req_cmd, -1);
            return;
        }
        m->req_len = 0;
        m->req_started = true;
        p += MSPV2_HEADER_LEN;
        n -= MSPV2_HEADER_LEN;
    } else if (!m->req_started || seq != ((m->req_seq + 1) & STATUS_SEQ_MASK)) {
        m->req_started = false; /* chunk lost: wait for the radio to send the request again */
        return;
    }
    m->req_seq = seq;

    const uint16_t missing = m->req_size - m->req_len;
    if (n > missing) {
        n = (uint8_t)missing; /* the last chunk is padded */
    }
    memcpy(m->req + m->req_len, p, n);
    m->req_len += n;
    if (m->req_len < m->req_size) {
        return; /* more chunks to come */
    }

    m->req_started = false;
    const int reply_len = m->handler(m->req_cmd, m->req, m->req_len, m->reply, sizeof(m->reply));
    start_reply(m, m->req_cmd, reply_len);
}

uint8_t msp_tlm_next_chunk(msp_tlm_t *m, uint8_t *out, uint8_t max)
{
    if (!m->reply_pending) {
        return 0;
    }
    uint8_t n = 0;
    uint8_t status = (uint8_t)((m->reply_seq++ & STATUS_SEQ_MASK) | (MSP_VERSION << STATUS_VERSION_SHIFT));

    if (!m->reply_header_sent) {
        status |= STATUS_START;
        if (m->reply_error) {
            status |= STATUS_ERROR;
        }
        out[n++] = status;
        out[n++] = 0; /* flags */
        out[n++] = (uint8_t)m->reply_cmd;
        out[n++] = (uint8_t)(m->reply_cmd >> 8);
        out[n++] = (uint8_t)m->reply_size;
        out[n++] = (uint8_t)(m->reply_size >> 8);
        m->reply_header_sent = true;
    } else {
        out[n++] = status;
    }

    while (n < max && m->reply_pos < m->reply_size) {
        out[n++] = m->reply[m->reply_pos++];
    }
    if (m->reply_pos >= m->reply_size) {
        m->reply_pending = false;
    }
    return n;
}
