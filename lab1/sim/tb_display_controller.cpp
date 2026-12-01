#include <iostream>
#include <bitset>
#include <cstdint>
#include <cstdlib>
#include <ctime>
#include <memory>
#include <string>
#include <vector>
#include <verilated.h>
#include <verilated_vcd_c.h>
#include "VDisplayController.h"
#include "utils.h"

// Physical & timing parameters for persistence-of-vision (POV) simulation
constexpr int      NUM_DIGITS        = 8;
constexpr uint64_t CLK_FREQ_HZ       = 100000000ULL; // 100 MHz FPGA clock
constexpr uint64_t CLOCK_PERIOD_NS   = 10ULL;        // 10 ns per clock cycle
constexpr uint64_t POV_DURATION_MS   = 20ULL;        // Human eye persistence of vision (~20 ms, i.e., 50 Hz)
constexpr uint64_t CYCLES_PER_DIGIT  = 1ULL;         // Current DisplayController switches digit every 1 clk
constexpr uint64_t WINDOW_CYCLES     = (CLK_FREQ_HZ / 1000ULL) * POV_DURATION_MS; // 2,000,000 cycles (20 ms)
constexpr uint64_t SCAN_ROUNDS       = WINDOW_CYCLES / (NUM_DIGITS * CYCLES_PER_DIGIT); // 250,000 rounds
constexpr uint64_t TOTAL_TEST_CYCLES = SCAN_ROUNDS * NUM_DIGITS * CYCLES_PER_DIGIT;
constexpr uint64_t VCD_TRACE_CYCLES  = 32ULL;        // Dump first 32 cycles (4 rounds) to keep VCD small

// Active-low 7-segment encodings (CA..CG)
constexpr uint8_t SEG_OFF = 0b1111111; // All segments off (digit should NOT light up)
constexpr uint8_t SEG_DIGITS[10] = {
    0b0000001, // 0
    0b1001111, // 1
    0b0010010, // 2
    0b0000110, // 3
    0b1001100, // 4
    0b0100100, // 5
    0b0100000, // 6
    0b0001111, // 7
    0b0000000, // 8
    0b0000100  // 9
};

struct TestCase {
  std::string name;
  // Encoding for each digit: 0..9 for decimal digits, -1 for OFF (should not light up)
  int digits[NUM_DIGITS];
};

static std::string format_digits(const int digits[NUM_DIGITS]) {
  std::string s;
  s.reserve(NUM_DIGITS);
  // Display from AN7 (MSB) down to AN0 (LSB)
  for (int i = NUM_DIGITS - 1; i >= 0; --i) {
    s.push_back((digits[i] >= 0 && digits[i] <= 9) ? static_cast<char>('0' + digits[i]) : '_');
  }
  return s;
}

static uint8_t digit_to_seg(int d) {
  return (d >= 0 && d <= 9) ? SEG_DIGITS[d] : SEG_OFF;
}

// Pack N 7-segment patterns into a single 56-bit bus (digits[0] -> AN0, digits[7] -> AN7)
static uint64_t pack_segments(const int digits[NUM_DIGITS]) {
  uint64_t packed = 0;
  for (int i = 0; i < NUM_DIGITS; ++i) {
    packed |= (static_cast<uint64_t>(digit_to_seg(digits[i])) << (i * 7));
  }
  return packed;
}

int main(int argc, char** argv) {
  const auto contextp = std::make_unique<VerilatedContext>();
  contextp->commandArgs(argc, argv);
  contextp->traceEverOn(true);

  auto dut = std::make_unique<VDisplayController>(contextp.get());
  auto tfp = std::make_unique<VerilatedVcdC>();
  dut->trace(tfp.get(), 99);
  tfp->open("display_controller.vcd");

  INFO("POV Window: %llu ms | Clock: %llu MHz | Scan Rounds: %llu (%llu cycles/test)\n",
       static_cast<unsigned long long>(POV_DURATION_MS),
       static_cast<unsigned long long>(CLK_FREQ_HZ / 1000000ULL),
       static_cast<unsigned long long>(SCAN_ROUNDS),
       static_cast<unsigned long long>(TOTAL_TEST_CYCLES));

  // Test cases:
  // 1. All 8 digits & all 7 segments ON (88888888)
  // 2. All 8 digits OFF (________)
  // 3. Random 8-digit numbers (including cases with random blanked digits)
  std::vector<TestCase> test_cases;
  test_cases.push_back({"All on (88888888)", {8, 8, 8, 8, 8, 8, 8, 8}});
  test_cases.push_back({"All off (________)", {-1, -1, -1, -1, -1, -1, -1, -1}});

  std::srand(static_cast<unsigned int>(std::time(nullptr)));
  constexpr int NUM_RANDOM_TESTS = 5;
  for (int r = 0; r < NUM_RANDOM_TESTS; ++r) {
    TestCase tc;
    for (int i = 0; i < NUM_DIGITS; ++i) {
      if (r < 3) {
        // Pure random 8-digit decimal number (0..9)
        tc.digits[i] = std::rand() % 10;
      } else {
        // Random 8-digit pattern with ~25% chance of a digit being OFF (-1)
        tc.digits[i] = (std::rand() % 4 == 0) ? -1 : (std::rand() % 10);
      }
    }
    tc.name = "Random #" + std::to_string(r + 1) + " (" + format_digits(tc.digits) + ")";
    test_cases.push_back(tc);
  }

  bool success = true;
  uint64_t global_cycle = 0;

  auto step_clock = [&](bool record_vcd) {
    dut->clk = 1;
    dut->eval();
    if (record_vcd) {
      tfp->dump(contextp->time());
    }
    contextp->timeInc(CLOCK_PERIOD_NS / 2);

    dut->clk = 0;
    dut->eval();
    if (record_vcd) {
      tfp->dump(contextp->time());
    }
    contextp->timeInc(CLOCK_PERIOD_NS / 2);
    global_cycle++;
  };

  // Initial state before first rising edge
  dut->clk = 0;
  dut->in = pack_segments(test_cases[0].digits);
  dut->eval();
  tfp->dump(contextp->time());
  contextp->timeInc(CLOCK_PERIOD_NS / 2);

  for (const auto& tc : test_cases) {
    dut->in = pack_segments(tc.digits);
    dut->eval();

    // Per-digit accumulated lit segment mask (1 = segment lit at least once during POV window)
    uint8_t  lit_seg_mask[NUM_DIGITS] = {0};
    uint64_t lit_cycles[NUM_DIGITS]   = {0};

    for (uint64_t c = 0; c < TOTAL_TEST_CYCLES; ++c) {
      uint8_t an_val  = dut->an & ((1u << NUM_DIGITS) - 1);
      uint8_t seg_val = dut->seg & 0x7F;

      // Active-low AN: count how many digits are selected simultaneously
      uint8_t active_an_mask = (~an_val) & ((1u << NUM_DIGITS) - 1);
      if (__builtin_popcount(active_an_mask) != 1) {
        ERROR("[%s] Cycle %llu: expected exactly 1 active AN, got AN=%s\n",
              tc.name.c_str(),
              static_cast<unsigned long long>(c),
              std::bitset<NUM_DIGITS>(an_val).to_string().c_str());
        success = false;
        goto finish;
      }

      // Active-low SEG: a segment LED lights up iff its digit's AN==0 and segment==0
      uint8_t seg_on_mask = (~seg_val) & 0x7F;
      for (int i = 0; i < NUM_DIGITS; ++i) {
        if ((active_an_mask >> i) & 1u) {
          lit_seg_mask[i] |= seg_on_mask;
          if (seg_on_mask != 0) {
            lit_cycles[i]++;
          }
        }
      }

      step_clock(global_cycle < VCD_TRACE_CYCLES);
    }

    // Verify POV result for every digit:
    // 1. Every digit that SHOULD light up must have been lit with exact expected segments.
    // 2. Every digit that should NOT light up must never have any segment lit.
    INFO("Checking case: %s\n", tc.name.c_str());
    for (int i = 0; i < NUM_DIGITS; ++i) {
      uint8_t expected_lit_mask = (~digit_to_seg(tc.digits[i])) & 0x7F;
      bool should_light = (expected_lit_mask != 0);
      bool actually_lit = (lit_seg_mask[i] != 0);

      if (should_light && !actually_lit) {
        ERROR("  Digit AN%d SHOULD light up (digit %d), but never lit during %llu ms POV window!\n",
              i, tc.digits[i], static_cast<unsigned long long>(POV_DURATION_MS));
        success = false;
        goto finish;
      }

      if (!should_light && actually_lit) {
        ERROR("  Digit AN%d should NOT light up, but lit with seg mask %s (%llu cycles)!\n",
              i,
              std::bitset<7>(lit_seg_mask[i]).to_string().c_str(),
              static_cast<unsigned long long>(lit_cycles[i]));
        success = false;
        goto finish;
      }

      if (lit_seg_mask[i] != expected_lit_mask) {
        ERROR("  Digit AN%d segment mismatch: expected lit=%s, actual lit=%s\n",
              i,
              std::bitset<7>(expected_lit_mask).to_string().c_str(),
              std::bitset<7>(lit_seg_mask[i]).to_string().c_str());
        success = false;
        goto finish;
      }
    }
    SUCCESS("  [PASS] %s (all %llu rounds verified)\n",
            tc.name.c_str(), static_cast<unsigned long long>(SCAN_ROUNDS));
  }

  SUCCESS("==== tb_display_controller passed ====\n");

finish:
  tfp->close();
  return success ? 0 : 1;
}
