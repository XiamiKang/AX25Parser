# AX25Parser

[![Swift](https://img.shields.io/badge/Swift-5.7+-orange.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/platforms-iOS%20%7C%20macOS-lightgrey.svg)](https://swift.org)

A Swift parser for the **AX.25 amateur radio protocol** with a built-in **AFSK1200 sound-card modem** (1200 baud, 1200/2200 Hz). Ported from [javAX25](https://github.com/sivantoledo/javAX25) by Sivan Toledo.

AX.25 is the data-link layer protocol used by amateur radio operators for packet radio, APRS, and other digital communications. This library provides both frame-level protocol parsing and real-time DSP modulation/demodulation.

## Features

- **AX.25 frame construction & parsing** — address encoding, CRC-CCITT, bit stuffing, TNC2 formatting
- **AFSK1200 modulation** — NRZI encoding, Direct Digital Synthesis, preamble/trailer flags, CSMA/CA
- **AFSK1200 demodulation** — FIR band-pass filtering, complex correlation, zero-crossing bit timing recovery
- **Dual demodulator** — runs flat (discriminator) and 6dB de-emphasis paths in parallel with automatic deduplication
- **8 sample rates** — 9600 / 11025 / 12000 / 16000 / 22050 / 24000 / 44100 / 48000 Hz (8000 Hz auto-interpolated to 16000)
- **PTT control protocol** — half-duplex transmit/receive switching via serial RTS/DTR

## Installation

### Swift Package Manager

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/your/AX25Parser.git", from: "1.0.0")
]
```

Or in Xcode: **File → Add Package Dependencies...** → enter the repository URL.

## 使用示例

### 发送 AX.25 数据包

```swift
import AX25Parser

// 构造 APRS 数据包
let packet = Packet(
    destination: "APRS",
    source: "N0CALL-9",
    path: ["WIDE1-1", "WIDE2-2"],
    control: Packet.AX25_CONTROL_APRS,
    protocolID: Packet.AX25_PROTOCOL_NO_LAYER_3,
    payload: [UInt8](">Test Message".utf8)
)

print(packet)
// [N0CALL-9>APRS,WIDE1-1,WIDE2-2:>Test Message]

// 创建 48kHz 调制器并生成音频采样
let modulator = AFSK1200Modulator(sampleRate: 48000)
modulator.prepareToTransmit(packet)

let samples = modulator.getTxSamplesBuffer()
while true {
    let n = modulator.getSamples()
    guard n > 0 else { break }
    playAudio(Array(samples[0..<n]))  // Float PCM → AudioUnit / AVAudioEngine
}

// 发送连续 Flags (用于调机测试)
modulator.prepareToTransmitFlags(seconds: 5)
// ... 同上循环
```

### 接收并解码数据包

```swift
import AX25Parser
import AVFoundation

class RadioReceiver: PacketHandler {
    let demodulator: AFSK1200MultiDemodulator

    init() throws {
        demodulator = try AFSK1200MultiDemodulator(
            sampleRate: 48000,
            handler: self
        )
    }

    // PacketHandler 回调
    func handlePacket(_ bytes: [UInt8]) {
        print(Packet.format(bytes))
        // [N0CALL-9>APRS,WIDE1-1,WIDE2-2:>Test Message]

        // 解析为结构化数据
        let pkt = Packet(bytes)
        pkt.parse()
        print(pkt.source)           // "N0CALL-9"
        print(pkt.destination)      // "APRS"
        print(pkt.path ?? [])       // ["WIDE1-1", "WIDE2-2"]
    }

    // 从麦克风/AudioUnit 回调中喂入音频采样
    func feedAudio(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData else { return }
        demodulator.addSamples(
            UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)),
            count: Int(buffer.frameLength)
        )
    }
}
```

### 原始帧操作

```swift
// 从 AX.25 原始字节构造 (不含 CRC)
let raw: [UInt8] = [0x82, 0xa0, 0x8a, 0xa0, ...]
let packet = Packet(raw)

// CRC 校验
if packet.terminate() {
    packet.parse()
    print(packet)
}

// 取回带/不带 CRC 的字节
let wcrc = packet.bytesWithCRC()
let raw2 = packet.bytesWithoutCRC()

// 静态格式化
print(Packet.format(raw2))
// [N0CALL>APRS,WIDE1-1,WIDE2-2:...]
```

### 自定义 PTT 控制

```swift
import AX25Parser

class SerialPTT: TransmitController {
    func startTransmitter() { /* 置 RTS/DTR → 发射 */ }
    func stopTransmitter()  { /* 释放 RTS/DTR → 接收 */ }
    func close()            { /* 关闭串口 */ }
}
```

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│                        AX25Parser                        │
│    Packet (construction / parsing / CRC / format)        │
└──────────────┬─────────────────────────────┬─────────────┘
               │                             │
     ┌─────────▼─────────┐       ┌──────────▼──────────┐
     │  AFSK1200Modulator │       │ AFSK1200Demodulator  │
     │                    │       │                      │
     │  • NRZI encoding   │       │  • FIR band-pass     │
     │  • Bit stuffing    │       │  • 1200/2200Hz corr. │
     │  • DDS synthesis   │       │  • Bit timing recov. │
     │  • Preamble/trailer│       │  • NRZI decode       │
     └─────────┬─────────┘       │  • Bit unstuffing     │
               │                 │  • Flag sync          │
               │                 └──────────┬──────────┘
               │                            │
     ┌─────────▼────────────────────────────▼──────────┐
     │           AFSK1200MultiDemodulator               │
     │  Dual demod (flat + 6dB) + automatic dedup      │
     └────────────────────┬────────────────────────────┘
                          │
              ┌───────────▼───────────┐
              │   SoundcardConsumer   │
              │  Peak level tracking  │
              └───────────────────────┘
```

### Signal Flow

```
📻 Receive:
  MIC / radio audio → Float PCM
    → AFSK1200MultiDemodulator
      → Demodulator 1 (0dB flat)
      → Demodulator 2 (6dB de-emphasis)
    → Duplicate elimination → PacketHandler.handlePacket()

📻 Transmit:
  Packet (destination, source, path, payload)
    → AFSK1200Modulator
      → NRZI + bit stuffing + DDS
    → Float PCM → speaker / radio
```

### AX.25 Frame Layout

```
┌──────┬────────┬────────┬──────────┬──────┬─────┬──────────┬──────┐
│ Flag │ Dest   │ Source │ DigiPath │ Ctrl │ PID │ Payload  │ FCS  │
│ 0x7E │ 7 octs │ 7 octs │ 7×N octs │ 1    │ 1   │ 1-256    │ 2    │
└──────┴────────┴────────┴──────────┴──────┴─────┴──────────┴──────┘
```

## Requirements

- Swift 5.7+
- iOS 14+ / macOS 11+

## License

GNU General Public License v2.0 or later.

Based on [javAX25](https://github.com/sivantoledo/javAX25) by Sivan Toledo, and [javAPRSIGate](https://github.com/ae5pl/javAPRSIGate) by Peter Loveall AE5PL.
