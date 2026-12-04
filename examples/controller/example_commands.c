/*
 * Example MSP command handler for msp_tlm.c: the commands the "MSP link"
 * cookbook tool uses. A real controller dispatches to its own settings.
 * https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
 */
#include <string.h>

#include "msp_tlm.h"

#define MSP_API_VERSION  1
#define MSP_NAME         10
#define MSP_SET_NAME     11
#define MSP_EEPROM_WRITE 250

#define NAME_MAX 16

static char craft_name[NAME_MAX + 1] = "My model";

/* Stand-ins for your firmware. */
static bool is_armed(void) { return false; }
static void save_settings(void) { /* write settings to flash */ }

int example_msp_handler(uint16_t cmd, const uint8_t *req, uint16_t req_len,
                        uint8_t *reply, uint16_t reply_max)
{
    (void)reply_max; /* every reply here is far below MSP_TLM_MAX_REPLY */

    switch (cmd) {
    case MSP_API_VERSION:
        reply[0] = 0;  /* protocol version */
        reply[1] = 1;  /* API major */
        reply[2] = 0;  /* API minor */
        return 3;

    case MSP_NAME: {
        const size_t n = strlen(craft_name);
        memcpy(reply, craft_name, n);
        return (int)n;
    }

    case MSP_SET_NAME: {
        const uint16_t n = req_len < NAME_MAX ? req_len : NAME_MAX;
        memcpy(craft_name, req, n);
        craft_name[n] = '\0';
        return 0; /* an empty reply acknowledges the write */
    }

    case MSP_EEPROM_WRITE:
        if (is_armed()) {
            return -1;
        }
        save_settings();
        return 0;

    default:
        return -1; /* unknown command: error reply */
    }
}
