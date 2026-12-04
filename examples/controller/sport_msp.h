/*
 * MSP over S.Port, controller side.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 *
 * The receiver is the S.Port master. It writes the radio's MSP requests on
 * the bus as frames to physical ID 0x0D, and polls this controller on
 * physical ID 0x1B. Each poll is answered with one 6-byte reply chunk while a
 * reply is pending, otherwise with sensor data (or nothing).
 */
#ifndef SPORT_MSP_H
#define SPORT_MSP_H

#include <stdbool.h>
#include <stdint.h>

#include "msp_tlm.h"

/* Sends bytes on the S.Port line (half duplex: switch to transmit, send, switch back). */
typedef void (*sport_write_t)(const uint8_t *data, uint8_t len);

typedef struct {
    msp_tlm_t    *msp;
    sport_write_t write;
    uint8_t       state;
    uint8_t       frame[8]; /* D0..D7, unstuffed */
    uint8_t       n;
    bool          unstuff_next;
} sport_msp_t;

void sport_msp_init(sport_msp_t *s, msp_tlm_t *msp, sport_write_t write);

/* Feed every byte received on the S.Port line. */
void sport_msp_byte(sport_msp_t *s, uint8_t b);

#endif
