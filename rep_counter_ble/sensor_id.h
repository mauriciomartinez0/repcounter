// Sensor identity: what tells one RepCounter apart from another in the same
// gym. Plain C++ (no Arduino), shared with the host test
// (test/sensor_id_test.cpp).
//
// Full id
//   The nRF52840 burns a 64-bit random device id into FICR at the factory
//   (NRF_FICR->DEVICEID[0], DEVICEID[1]). It never changes, survives
//   reflashing and needs no provisioning:
//       id = (DEVICEID[1] << 32) | DEVICEID[0]
//   Written as 16 uppercase hex digits, most significant first: the same
//   string Adafruit's getMcuUniqueID() gives, and the DIS serial number.
//
// Short id (what people read: "RepCounter-3FA2")
//   The four 16-bit words of the full id XORed together, as 4 uppercase hex
//   digits:
//       short = (id ^ id >> 16 ^ id >> 32 ^ id >> 48) & 0xFFFF
//   Every bit of the id counts. 16 bits are for telling apart the handful of
//   sensors in one room (10 sensors: about 0.07 % chance two share a short
//   id), not a global identity; the app keys on the full id when it has it.
//   The app repeats this fold (SensorIdentity.shortId), so both must change
//   together.
//
// Manufacturer-specific data (AD type 0xFF), in the scan response, 11 bytes:
//   0..1  company id, little endian: 0xFFFF, the Bluetooth SIG value reserved
//         for tests and internal use. Replace with a real one before selling.
//   2     version of this layout (1)
//   3..10 full id, most significant byte first (reads like the hex string)

#ifndef SENSOR_ID_H
#define SENSOR_ID_H

#include <stdint.h>

namespace sensorid {

static const uint16_t COMPANY_ID = 0xFFFF;
static const uint8_t MANUFACTURER_DATA_VERSION = 1;
static const uint8_t MANUFACTURER_DATA_LEN = 11;

static const char NAME_PREFIX[] = "RepCounter-";
// "RepCounter-" + 4 digits + terminator
static const uint8_t NAME_SIZE = sizeof(NAME_PREFIX) - 1 + 4 + 1;
static const uint8_t FULL_HEX_SIZE = 16 + 1;

inline uint64_t fromDeviceId(uint32_t deviceId0, uint32_t deviceId1) {
  return ((uint64_t)deviceId1 << 32) | deviceId0;
}

inline uint16_t shortId(uint64_t id) {
  return (uint16_t)((id ^ (id >> 16) ^ (id >> 32) ^ (id >> 48)) & 0xFFFF);
}

/* `digits` uppercase hex digits of `value`, most significant first, then a
   terminator. `out` holds digits + 1. */
inline void writeHex(uint64_t value, uint8_t digits, char *out) {
  static const char HEX_DIGITS[] = "0123456789ABCDEF";
  for (uint8_t i = 0; i < digits; i++) {
    out[digits - 1 - i] = HEX_DIGITS[value & 0x0F];
    value >>= 4;
  }
  out[digits] = '\0';
}

/* "0123456789ABCDEF": 16 digits. `out` holds FULL_HEX_SIZE. */
inline void formatFullId(uint64_t id, char *out) { writeHex(id, 16, out); }

/* "RepCounter-3FA2". `out` holds NAME_SIZE. */
inline void formatName(uint64_t id, char *out) {
  uint8_t n = 0;
  for (; NAME_PREFIX[n] != '\0'; n++) out[n] = NAME_PREFIX[n];
  writeHex(shortId(id), 4, out + n);
}

/* The manufacturer data above. `out` holds MANUFACTURER_DATA_LEN. */
inline void manufacturerData(uint64_t id, uint8_t *out) {
  out[0] = (uint8_t)(COMPANY_ID & 0xFF);
  out[1] = (uint8_t)(COMPANY_ID >> 8);
  out[2] = MANUFACTURER_DATA_VERSION;
  for (uint8_t i = 0; i < 8; i++) out[3 + i] = (uint8_t)(id >> (56 - 8 * i));
}

}  // namespace sensorid

#endif
