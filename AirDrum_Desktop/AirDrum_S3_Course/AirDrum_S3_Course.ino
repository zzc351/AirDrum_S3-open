/*
 * AirDrum-S3 课设精简版 | ESP32-S3 + MPU6050 / MPU6500 | BLE MIDI
 *
 * BUILD_MODE = 0：一块 ESP32 接两块传感器。两块共用 SDA GPIO4、SCL GPIO5 和 GND。
 *                 右槌 AD0 接 GND（0x68），左槌 AD0 接 3V3（0x69）。
 * BUILD_MODE = 1：独立右槌，上传到右手 ESP32。
 * BUILD_MODE = 2：独立左槌，上传到左手 ESP32。
 *                 独立模式下各接自己的传感器，AD0 都接 GND。
 *
 * 串口 115200。1～6 试听，d 开关诊断日志，f 切换连敲保护时间。
 */
#include <Arduino.h>
#include <Wire.h>
#include <math.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>

#ifndef BUILD_MODE
#define BUILD_MODE 2
#endif

namespace CFG {
  constexpr uint8_t SDA_PIN = 4;
  constexpr uint8_t SCL_PIN = 5;
  constexpr uint32_t SAMPLE_US = 5000;
  constexpr int CALIBRATION_SAMPLES = 300;
  constexpr float GYRO_SCALE = 16.4f;
  constexpr float ACCEL_SCALE = 4096.0f;

  // 两个传感器安装方向相同时，先使用同一组符号。
  constexpr float RIGHT_DOWN_SIGN = -1.0f;
  constexpr float LEFT_DOWN_SIGN = -1.0f;
  constexpr float RIGHT_SIDE_SIGN = 1.0f;
  constexpr float LEFT_SIDE_SIGN = 1.0f;

  constexpr float DOWN_THRESHOLD = 300.0f;
  constexpr float SIDE_THRESHOLD = 350.0f;
  constexpr float DOWN_DOMINANCE = 1.20f;
  constexpr float SIDE_DOMINANCE = 1.40f;
  constexpr uint8_t DIRECTION_SAMPLES = 2;
  constexpr float ACCEL_HIT_THRESHOLD = 5.0f;
  constexpr float DROP_RATIO = 0.50f;
  constexpr uint32_t MIN_SWING_MS = 15;
  constexpr uint32_t MAX_SWING_MS = 350;
  constexpr uint32_t NORMAL_REFRACTORY_MS = 220;
  constexpr uint32_t NORMAL_QUIET_MS = 60;
  constexpr uint32_t FAST_REFRACTORY_MS = 70;
  constexpr uint32_t FAST_QUIET_MS = 15;
  constexpr float REBOUND_DPS = 100.0f;
  constexpr float REARM_DPS = 150.0f;
  constexpr uint32_t NOTE_OFF_MS = 40;
}

constexpr uint8_t TEST_NOTES[] = {36, 38, 42, 46, 45, 49};
constexpr const char *MIDI_SERVICE = "03B80E5A-EDE8-4B33-A751-6CE34EC4C700";
constexpr const char *MIDI_CHARACTERISTIC = "7772E5DB-3868-4112-A1A9-F2669D106BF3";

enum class Direction : uint8_t { None, Down, PositiveZ, NegativeZ };
enum class Phase : uint8_t { Idle, Swing, Recovery };
struct MotionVector {
  float x;
  float y;
  float z;
};

struct StickConfig {
  const char *name;
  uint8_t address;
  float downSign;
  float sideSign;
  uint8_t downNote;
  uint8_t positiveNote;
  uint8_t negativeNote;
};

struct StickState {
  float bias[3] = {};
  Phase phase = Phase::Idle;
  Direction candidate = Direction::None;
  Direction locked = Direction::None;
  uint8_t candidateCount = 0;
  uint8_t dropCount = 0;
  uint32_t swingTime = 0;
  uint32_t hitTime = 0;
  uint32_t quietTime = 0;
  bool quiet = false;
  bool reboundSeen = false;
  float peak = 0.0f;
  uint32_t lastError = 0;
};

#if BUILD_MODE == 0
constexpr const char *DEVICE_NAME = "AirDrum-S3 Pro Kit";
constexpr StickConfig STICKS[] = {
  {"右槌", 0x68, CFG::RIGHT_DOWN_SIGN, CFG::RIGHT_SIDE_SIGN, 36, 49, 45},
  {"左槌", 0x69, CFG::LEFT_DOWN_SIGN, CFG::LEFT_SIDE_SIGN, 38, 46, 42}
};
#elif BUILD_MODE == 1
constexpr const char *DEVICE_NAME = "AirDrum-S3 Pro Right";
constexpr StickConfig STICKS[] = {
  {"右槌", 0x68, CFG::RIGHT_DOWN_SIGN, CFG::RIGHT_SIDE_SIGN, 36, 49, 45}
};
#elif BUILD_MODE == 2
constexpr const char *DEVICE_NAME = "AirDrum-S3 Pro Left";
constexpr StickConfig STICKS[] = {
  {"左槌", 0x68, CFG::LEFT_DOWN_SIGN, CFG::LEFT_SIDE_SIGN, 38, 46, 42}
};
#else
#error "BUILD_MODE must be 0, 1 or 2"
#endif

constexpr size_t STICK_COUNT = sizeof(STICKS) / sizeof(STICKS[0]);
StickState sticks[STICK_COUNT];
bool fastMode = true;

BLECharacteristic *midiChar = nullptr;
volatile bool bleConnected = false;
bool wasConnected = false;
bool debugEnabled = false;
uint32_t lastSampleUs = 0;
uint32_t lastDebugMs = 0;

struct NoteState {
  bool active;
  uint32_t offTime;
};
NoteState notes[128] = {};

bool writeRegister(uint8_t address, uint8_t reg, uint8_t value) {
  Wire.beginTransmission(address);
  Wire.write(reg);
  Wire.write(value);
  return Wire.endTransmission() == 0;
}

bool readRegisters(uint8_t address, uint8_t reg, uint8_t *data, uint8_t length) {
  Wire.beginTransmission(address);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom(address, length, static_cast<uint8_t>(true)) != length) {
    while (Wire.available()) Wire.read();
    return false;
  }
  for (uint8_t i = 0; i < length; ++i) {
    if (!Wire.available()) return false;
    data[i] = static_cast<uint8_t>(Wire.read());
  }
  return true;
}

bool readFrame(uint8_t address, int16_t *raw) {
  uint8_t data[14];
  if (!readRegisters(address, 0x3B, data, sizeof(data))) return false;
  for (uint8_t i = 0; i < 7; ++i) {
    raw[i] = static_cast<int16_t>(
      (static_cast<uint16_t>(data[2 * i]) << 8) | data[2 * i + 1]
    );
  }
  return true;
}

bool setupSensor(uint8_t address) {
  uint8_t who = 0;
  bool recognized = false;
  for (int attempt = 0; attempt < 5; ++attempt) {
    if (readRegisters(address, 0x75, &who, 1) && (who == 0x68 || who == 0x70)) {
      recognized = true;
      break;
    }
    delay(20);
  }

  Serial.printf("I2C 0x%02X / WHO_AM_I 0x%02X / %s\n",
                static_cast<unsigned>(address), static_cast<unsigned>(who),
                recognized ? "识别成功" : "无有效响应");
  if (!recognized || !writeRegister(address, 0x6B, 0x01)) return false;
  delay(100);

  return writeRegister(address, 0x1A, 0x02) && // DLPF
         writeRegister(address, 0x19, 0x04) && // 200 Hz
         writeRegister(address, 0x1B, 0x18) && // ±2000 deg/s
         writeRegister(address, 0x1C, 0x10);   // ±8 g
}

bool calibrateSticks() {
  Serial.println("两槌保持静止，正在校准陀螺仪。");
  double sums[STICK_COUNT][3] = {};
  for (int sample = 0; sample < CFG::CALIBRATION_SAMPLES; ++sample) {
    for (size_t i = 0; i < STICK_COUNT; ++i) {
      int16_t raw[7];
      if (!readFrame(STICKS[i].address, raw)) {
        Serial.printf("%s校准时读取失败。\n", STICKS[i].name);
        return false;
      }
      for (size_t axis = 0; axis < 3; ++axis) sums[i][axis] += raw[4 + axis];
    }
    delay(5);
  }
  for (size_t i = 0; i < STICK_COUNT; ++i) {
    for (size_t axis = 0; axis < 3; ++axis) {
      sticks[i].bias[axis] = sums[i][axis] / (CFG::GYRO_SCALE * CFG::CALIBRATION_SAMPLES);
    }
  }
  return true;
}

class MidiCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { bleConnected = true; }
  void onDisconnect(BLEServer *) override { bleConnected = false; }
};

void startMidi() {
  BLEDevice::init(DEVICE_NAME);
  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new MidiCallbacks());
  BLEService *service = server->createService(MIDI_SERVICE);
  midiChar = service->createCharacteristic(
    MIDI_CHARACTERISTIC,
    BLECharacteristic::PROPERTY_READ |
    BLECharacteristic::PROPERTY_WRITE_NR |
    BLECharacteristic::PROPERTY_NOTIFY
  );
  midiChar->addDescriptor(new BLE2902());
  service->start();
  BLEAdvertising *advertising = BLEDevice::getAdvertising();
  // 分开发送服务 UUID 和完整蓝牙名称，适配 31 字节广播数据。
  BLEAdvertisementData advertData;
  advertData.setFlags(0x06);
  advertData.setCompleteServices(BLEUUID(MIDI_SERVICE));
  BLEAdvertisementData scanData;
  scanData.setName(DEVICE_NAME);
  advertising->setAdvertisementData(advertData);
  advertising->setScanResponse(true);
  advertising->setScanResponseData(scanData);
  BLEDevice::startAdvertising();
}

void updateConnection() {
  const bool connected = bleConnected;
  if (!connected && wasConnected) {
    for (auto &note : notes) note.active = false;
    BLEDevice::startAdvertising();
    Serial.println("BLE 已断开，重新广播。");
  } else if (connected && !wasConnected) {
    Serial.println("BLE MIDI 已连接。");
  }
  wasConnected = connected;
}

void sendMidi(uint8_t status, uint8_t note, uint8_t velocity, uint32_t now) {
  if (!bleConnected || midiChar == nullptr) return;
  const uint16_t timestamp = now & 0x1FFF;
  uint8_t packet[] = {
    static_cast<uint8_t>(0x80 | ((timestamp >> 7) & 0x3F)),
    static_cast<uint8_t>(0x80 | (timestamp & 0x7F)),
    status, note, velocity
  };
  midiChar->setValue(packet, sizeof(packet));
  midiChar->notify();
}

void playNote(uint8_t number, uint8_t velocity, uint32_t now) {
  if (!bleConnected) return;
  NoteState &note = notes[number];
  if (note.active) sendMidi(0x89, number, 0, now);
  sendMidi(0x99, number, velocity, now);
  note.active = true;
  note.offTime = now + CFG::NOTE_OFF_MS;
}

void updateNoteOffs(uint32_t now) {
  for (size_t i = 0; i < sizeof(notes) / sizeof(notes[0]); ++i) {
    if (notes[i].active && static_cast<int32_t>(now - notes[i].offTime) >= 0) {
      sendMidi(0x89, static_cast<uint8_t>(i), 0, now);
      notes[i].active = false;
    }
  }
}

uint8_t velocityFromPeak(float peak) {
  const float scaled = fmaxf(0.0f, fminf(1.0f, (peak - 300.0f) / 1200.0f));
  return static_cast<uint8_t>(roundf(1.0f + 126.0f * powf(scaled, 0.70f)));
}

// 显式声明使用自定义类型的函数，避免 Arduino 自动生成声明时把类型放错位置。
const char *gestureLabel(Direction direction);
Direction classifyDirection(const StickConfig &cfg, const MotionVector &rate);
float projectedSpeed(const StickConfig &cfg, Direction direction, const MotionVector &rate);
void startRecovery(StickState &state, uint32_t now, bool allowFastRearm);
bool confirmSwing(StickState &state, Direction direction, float speed, uint32_t now);
void detectHit(const StickConfig &cfg, StickState &state, const MotionVector &rate,
               float accel, uint32_t now);
void sampleStick(const StickConfig &cfg, StickState &state, uint32_t now, bool logAxes);

const char *gestureLabel(Direction direction) {
  if (direction == Direction::Down) return "下敲";
  if (direction == Direction::NegativeZ) return "左挥";
  if (direction == Direction::PositiveZ) return "右挥";
  return "无";
}

Direction classifyDirection(const StickConfig &cfg, const MotionVector &rate) {
  const float down = cfg.downSign * rate.x;
  const float side = cfg.sideSign * rate.z;
  const float absZ = fabsf(side);
  if (down >= CFG::DOWN_THRESHOLD &&
      down > CFG::DOWN_DOMINANCE * fmaxf(fabsf(rate.y), absZ)) {
    return Direction::Down;
  }
  if (absZ >= CFG::SIDE_THRESHOLD &&
      absZ > CFG::SIDE_DOMINANCE * fmaxf(fabsf(rate.x), fabsf(rate.y))) {
    return side > 0.0f ? Direction::PositiveZ : Direction::NegativeZ;
  }
  return Direction::None;
}

float projectedSpeed(const StickConfig &cfg, Direction direction, const MotionVector &rate) {
  if (direction == Direction::None) return 0.0f;
  if (direction == Direction::Down) return cfg.downSign * rate.x;
  return (direction == Direction::PositiveZ ? cfg.sideSign : -cfg.sideSign) * rate.z;
}

void startRecovery(StickState &state, uint32_t now, bool allowFastRearm) {
  state.phase = Phase::Recovery;
  state.hitTime = now;
  state.quiet = false;
  state.reboundSeen = false;
  state.candidateCount = 0;
  state.candidate = Direction::None;
  if (!allowFastRearm) state.locked = Direction::None;
}

bool confirmSwing(StickState &state, Direction direction, float speed, uint32_t now) {
  if (direction == Direction::None) {
    state.candidate = Direction::None;
    state.candidateCount = 0;
    return false;
  }
  if (direction != state.candidate) {
    state.candidate = direction;
    state.candidateCount = 1;
    state.peak = speed;
  } else {
    ++state.candidateCount;
    state.peak = fmaxf(state.peak, speed);
  }
  if (state.candidateCount < CFG::DIRECTION_SAMPLES) return false;

  state.locked = direction;
  state.swingTime = now;
  state.dropCount = 0;
  state.phase = Phase::Swing;
  return true;
}

void detectHit(const StickConfig &cfg, StickState &state, const MotionVector &rate,
               float accel, uint32_t now) {
  switch (state.phase) {
    case Phase::Idle: {
      const Direction direction = classifyDirection(cfg, rate);
      confirmSwing(state, direction, projectedSpeed(cfg, direction, rate), now);
      return;
    }

    case Phase::Swing: {
      const uint32_t elapsed = now - state.swingTime;
      if (elapsed > CFG::MAX_SWING_MS) {
        startRecovery(state, now, false);
        return;
      }

      const float speed = projectedSpeed(cfg, state.locked, rate);
      state.peak = fmaxf(state.peak, speed);
      if (speed <= state.peak * CFG::DROP_RATIO) {
        if (state.dropCount < 2) ++state.dropCount;
      } else {
        state.dropCount = 0;
      }
      if (elapsed < CFG::MIN_SWING_MS ||
          (accel < CFG::ACCEL_HIT_THRESHOLD && state.dropCount < 2)) return;

      const size_t index = state.locked == Direction::Down ? 0 :
                           state.locked == Direction::NegativeZ ? 1 : 2;
      const uint8_t number = index == 0 ? cfg.downNote :
                             index == 1 ? cfg.negativeNote : cfg.positiveNote;
      const uint8_t velocity = velocityFromPeak(state.peak);
      playNote(number, velocity, now);
      if (debugEnabled) {
        Serial.printf("%s | %s | MIDI %u | 力度 %u\n", cfg.name, gestureLabel(state.locked),
                      static_cast<unsigned>(number), static_cast<unsigned>(velocity));
      }
      startRecovery(state, now, true);
      return;
    }

    case Phase::Recovery: {
      const uint32_t refractory = fastMode ? CFG::FAST_REFRACTORY_MS : CFG::NORMAL_REFRACTORY_MS;
      const uint32_t quietMs = fastMode ? CFG::FAST_QUIET_MS : CFG::NORMAL_QUIET_MS;
      const uint32_t elapsed = now - state.hitTime;

      if (fabsf(rate.x) < CFG::REARM_DPS &&
          fabsf(rate.y) < CFG::REARM_DPS && fabsf(rate.z) < CFG::REARM_DPS) {
        if (!state.quiet) {
          state.quiet = true;
          state.quietTime = now;
        }
        if (elapsed >= refractory && now - state.quietTime >= quietMs) {
          state.phase = Phase::Idle;
          state.candidate = Direction::None;
          state.candidateCount = 0;
          return;
        }
      } else {
        state.quiet = false;
      }

      const float speed = projectedSpeed(cfg, state.locked, rate);
      if (speed <= -CFG::REBOUND_DPS) state.reboundSeen = true;
      // 检测到回弹后可以快速同向再敲。反向回手本身不会触发另一种鼓。
      if (fastMode && elapsed >= refractory && state.reboundSeen &&
          state.locked != Direction::None) {
        const Direction next = classifyDirection(cfg, rate);
        confirmSwing(state, next == state.locked ? next : Direction::None, speed, now);
      }
      return;
    }
  }
}

void sampleStick(const StickConfig &cfg, StickState &state, uint32_t now, bool logAxes) {
  int16_t raw[7];
  if (!readFrame(cfg.address, raw)) {
    if (now - state.lastError >= 1000) {
      Serial.printf("%s I2C 读取失败。\n", cfg.name);
      state.lastError = now;
    }
    startRecovery(state, now, false);
    return;
  }

  const float ax = raw[0] / CFG::ACCEL_SCALE;
  const float ay = raw[1] / CFG::ACCEL_SCALE;
  const float az = raw[2] / CFG::ACCEL_SCALE;
  const float gx = raw[4] / CFG::GYRO_SCALE - state.bias[0];
  const float gy = raw[5] / CFG::GYRO_SCALE - state.bias[1];
  const float gz = raw[6] / CFG::GYRO_SCALE - state.bias[2];

  const MotionVector rate = {gx, gy, gz};
  detectHit(cfg, state, rate, sqrtf(ax * ax + ay * ay + az * az), now);
  if (logAxes) {
    Serial.printf("%s | Gyro X/Y/Z %.0f / %.0f / %.0f\n", cfg.name, gx, gy, gz);
  }
}

void setup() {
  Serial.begin(115200);
  delay(500);
  Serial.printf("\n%s\n", DEVICE_NAME);
  Wire.begin(CFG::SDA_PIN, CFG::SCL_PIN);
  Wire.setClock(100000);
  Wire.setTimeOut(50);
  delay(200);

  for (const auto &cfg : STICKS) {
    while (!setupSensor(cfg.address)) {
      Serial.printf("%s初始化失败，2 秒后重试。\n", cfg.name);
      delay(2000);
    }
  }
  while (!calibrateSticks()) delay(2000);

  startMidi();
  lastSampleUs = micros();
  Serial.println("就绪。1～6 试听，d 日志，f 快速连敲。");
}

void loop() {
  const uint32_t now = millis();
  updateConnection();
  updateNoteOffs(now);
  while (Serial.available()) {
    const int command = Serial.read();
    if (command >= '1' && command <= '6') {
      if (bleConnected) playNote(TEST_NOTES[command - '1'], 95, now);
      else Serial.println("请先连接本机 BLE MIDI。");
    } else if (command == 'f' || command == 'F') {
      fastMode = !fastMode;
      Serial.printf("快速连敲：%s\n", fastMode ? "开" : "关");
    } else if (command == 'd' || command == 'D') {
      debugEnabled = !debugEnabled;
      Serial.printf("轴向日志 %s\n", debugEnabled ? "开启" : "关闭");
    }
  }

  const uint32_t nowUs = micros();
  if (nowUs - lastSampleUs >= CFG::SAMPLE_US) {
    lastSampleUs = nowUs;
    const bool logAxes = debugEnabled && now - lastDebugMs >= 100;
    // 两根槌分别处理，每根有独立的方向、峰值和回手计时。
    for (size_t i = 0; i < STICK_COUNT; ++i) sampleStick(STICKS[i], sticks[i], now, logAxes);
    if (logAxes) lastDebugMs = now;
  }
  delayMicroseconds(100);
}
