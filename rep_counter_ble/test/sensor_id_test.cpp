// Host test for sensor_id.h: the derivation the app repeats
// (SensorIdentity in IOS/.../Sensor/SensorIdentity.swift) must give the
// same short id, name and manufacturer data.
//
//   g++ -std=c++17 -Wall -Wextra -I.. sensor_id_test.cpp -o sensor_id_test && ./sensor_id_test

#include <cstdio>
#include <cstring>

#include "sensor_id.h"

static int failures = 0;

static void expectStr(const char *what, const char *got, const char *want) {
  if (strcmp(got, want) != 0) {
    printf("FAIL %s: got %s, want %s\n", what, got, want);
    failures++;
  }
}

static void expectInt(const char *what, unsigned long long got, unsigned long long want) {
  if (got != want) {
    printf("FAIL %s: got %llX, want %llX\n", what, got, want);
    failures++;
  }
}

int main() {
  // DEVICEID[0] = 0x89ABCDEF, DEVICEID[1] = 0x01234567
  const uint64_t id = sensorid::fromDeviceId(0x89ABCDEFu, 0x01234567u);
  expectInt("fromDeviceId", id, 0x0123456789ABCDEFull);

  // 0x0123 ^ 0x4567 ^ 0x89AB ^ 0xCDEF = 0x0000
  expectInt("shortId zero", sensorid::shortId(id), 0x0000);
  // 0xD2A3 ^ 0x9E03 ^ 0x5A1C ^ 0xB7D2 = 0xA16E
  expectInt("shortId", sensorid::shortId(0xB7D25A1C9E03D2A3ull), 0xA16E);
  expectInt("shortId all ones", sensorid::shortId(0xFFFFFFFFFFFFFFFFull), 0x0000);
  expectInt("shortId one word", sensorid::shortId(0x000000000000F00Dull), 0xF00D);

  char full[sensorid::FULL_HEX_SIZE];
  sensorid::formatFullId(id, full);
  expectStr("formatFullId", full, "0123456789ABCDEF");

  char name[sensorid::NAME_SIZE];
  sensorid::formatName(0xB7D25A1C9E03D2A3ull, name);
  expectStr("formatName", name, "RepCounter-A16E");
  expectInt("name length", strlen(name), 15);
  expectInt("NAME_SIZE", sensorid::NAME_SIZE, 16);

  uint8_t data[sensorid::MANUFACTURER_DATA_LEN];
  sensorid::manufacturerData(id, data);
  const uint8_t want[] = {0xFF, 0xFF, 0x01, 0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF};
  expectInt("manufacturer data", memcmp(data, want, sizeof(want)) == 0, 1);

  // Scan response budget: name (2 + 15) + manufacturer data (2 + 11) <= 31.
  expectInt("scan response fits", (2 + 15) + (2 + sensorid::MANUFACTURER_DATA_LEN) <= 31, 1);

  if (failures == 0) printf("OK\n");
  return failures == 0 ? 0 : 1;
}
