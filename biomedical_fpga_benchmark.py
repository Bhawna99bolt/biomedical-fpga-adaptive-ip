# Copyright (c) 2026 Bhawna Ahirwar | MIT License
"""
biomedical_fpga_benchmark.py
Zero-dependency Python 3.8+ cycle-accurate golden reference model,
synthetic ECG/EMG/EEG pathology generator, dynamic power-saving profiler,
and automated RTL co-simulation suite for `biomedical_adaptive_ip`.
"""

import subprocess
import shutil
import sys
from dataclasses import dataclass
from typing import List, Tuple

def to_signed_16(val: int) -> int:
    val &= 0xFFFF
    return val - 0x10000 if val & 0x8000 else val

@dataclass
class CycleTrace:
    cycle: int
    mode: int
    sample: int
    dsp_clk_en: int
    feature_out: int
    rr_or_zc_metric: int
    event_flag: int
    haptic_alert_pulse: int

class BiomedicalAdaptiveIPModel:
    """Bit-accurate & cycle-accurate RTL golden reference model."""

    def __init__(
        self,
        bist_cycles: int = 128,
        golden_misr_sig: int = 0x90E7,
        alert_pulse_len: int = 8,
    ) -> None:
        self.bist_cycles = bist_cycles
        self.golden_misr_sig = golden_misr_sig
        self.alert_pulse_len = alert_pulse_len
        self.reset()

    def reset(self) -> None:
        self.bist_start_d = 0
        self.bist_active = 0
        self.bist_done = 0
        self.bist_pass = 0
        self.bist_cnt = 0
        self.lfsr_reg = 0xACE1
        self.misr_reg = 0x0000

        self.prev_sample = 0
        self.awake_hold = 0
        self.active_cycles = 0
        self.gated_cycles = 0

        self.pipe = [0] * 8
        self.ecg_peak_env = 64
        self.rr_counter = 40
        self.last_rr_interval = 40
        self.refractory_cnt = 0
        self.prev_sign = 0
        self.zc_accum = 0
        self.emg_win_cnt = 0
        self.eeg_energy_ema = 0

        self.feature_out = 0
        self.rr_or_zc_metric = 0
        self.event_flag = 0
        self.haptic_alert_pulse = 0
        self.alert_timer = 0

    def _reset_dsp_regs(self) -> None:
        self.pipe = [0] * 8
        self.ecg_peak_env = 64
        self.rr_counter = 40
        self.last_rr_interval = 40
        self.refractory_cnt = 0
        self.prev_sign = 0
        self.zc_accum = 0
        self.emg_win_cnt = 0
        self.eeg_energy_ema = 0
        self.feature_out = 0
        self.rr_or_zc_metric = 0

    def step(
        self,
        sample_valid: int,
        sample_in: int,
        mode_sel: int,
        wake_thresh: int,
        event_thresh: int,
        bist_start: int = 0,
    ) -> CycleTrace:
        sample_in = to_signed_16(sample_in)
        bist_start_pulse = 1 if (bist_start and not self.bist_start_d) else 0

        eff_valid = 1 if self.bist_active else sample_valid
        eff_sample = to_signed_16(self.lfsr_reg) if self.bist_active else sample_in
        eff_mode = (self.bist_cnt & 0x3) if self.bist_active else (mode_sel & 0x3)
        eff_wake = 16 if self.bist_active else (wake_thresh & 0xFFFF)
        eff_ethr = 256 if self.bist_active else (event_thresh & 0xFFFF)

        sample_delta_abs = abs(eff_sample - self.prev_sample) & 0xFFFF
        wake_trigger = 1 if (eff_valid and ((sample_delta_abs >= eff_wake) or self.bist_active)) else 0
        dsp_clk_en = 1 if (wake_trigger or self.awake_hold or self.bist_active) else 0

        abs_sample = abs(eff_sample) & 0xFFFF
        win_mav_8 = (sum(self.pipe) >> 3) & 0xFFFF

        next_feature = self.feature_out
        next_metric = self.rr_or_zc_metric
        next_event = 0

        if eff_mode == 0:
            next_feature = self.ecg_peak_env
            next_metric = self.last_rr_interval
            if (abs_sample > self.ecg_peak_env) and (abs_sample > eff_ethr) and (self.refractory_cnt == 0):
                if (self.rr_counter < 16) or (self.rr_counter > 120):
                    next_event = 1
        elif eff_mode == 1:
            next_feature = win_mav_8
            next_metric = self.zc_accum
            if (win_mav_8 >= eff_ethr) and (self.zc_accum >= 2):
                next_event = 1
        elif eff_mode == 2:
            next_feature = self.eeg_energy_ema
            next_metric = sample_delta_abs
            if self.eeg_energy_ema >= eff_ethr:
                next_event = 1
        else:
            next_feature = (win_mav_8 ^ sample_delta_abs) & 0xFFFF
            next_metric = self.ecg_peak_env
            next_event = 1 if (win_mav_8 >= eff_ethr) else 0

        cur_feature_out = self.feature_out
        cur_metric_out = self.rr_or_zc_metric
        cur_event_out = self.event_flag

        self.bist_start_d = bist_start
        if eff_valid:
            self.prev_sample = eff_sample
            self.awake_hold = wake_trigger
        else:
            self.awake_hold = 0

        if dsp_clk_en:
            self.active_cycles += 1
        else:
            self.gated_cycles += 1

        if bist_start_pulse and not self.bist_active:
            self.bist_active = 1
            self.bist_done = 0
            self.bist_pass = 0
            self.bist_cnt = 0
            self.lfsr_reg = 0xACE1
            self.misr_reg = 0x0000
        elif self.bist_active:
            lfsr_fb = (
                ((self.lfsr_reg >> 15) ^ (self.lfsr_reg >> 13) ^ (self.lfsr_reg >> 12) ^ (self.lfsr_reg >> 10))
                & 1
            )
            self.lfsr_reg = ((self.lfsr_reg << 1) | lfsr_fb) & 0xFFFF

            misr_fb = (
                ((self.misr_reg >> 15) ^ (self.misr_reg >> 13) ^ (self.misr_reg >> 12) ^ (self.misr_reg >> 10))
                & 1
            )
            next_misr = (
                (((self.misr_reg << 1) | misr_fb) & 0xFFFF)
                ^ cur_feature_out
                ^ cur_metric_out
                ^ cur_event_out
            ) & 0xFFFF
            self.misr_reg = next_misr

            if self.bist_cnt == (self.bist_cycles - 1):
                self.bist_active = 0
                self.bist_done = 1
                self.bist_pass = 1 if (next_misr == self.golden_misr_sig) else 0
            else:
                self.bist_cnt += 1

        if dsp_clk_en and eff_valid:
            self.event_flag = next_event
            if next_event and not self.bist_active:
                self.haptic_alert_pulse = 1
                self.alert_timer = self.alert_pulse_len - 1
            elif self.alert_timer > 0:
                self.alert_timer -= 1
            else:
                self.haptic_alert_pulse = 0
        elif self.alert_timer > 0:
            self.alert_timer -= 1
        else:
            self.haptic_alert_pulse = 0
            self.event_flag = 0

        if dsp_clk_en:
            if bist_start_pulse:
                self._reset_dsp_regs()
            elif eff_valid:
                self.pipe = [abs_sample] + self.pipe[:7]

                if (abs_sample > self.ecg_peak_env) and (abs_sample > eff_ethr) and (self.refractory_cnt == 0):
                    self.ecg_peak_env = (abs_sample - (abs_sample >> 3)) & 0xFFFF
                    self.last_rr_interval = self.rr_counter
                    self.rr_counter = 1
                    self.refractory_cnt = 8
                else:
                    if self.ecg_peak_env > 32:
                        self.ecg_peak_env = (self.ecg_peak_env - (self.ecg_peak_env >> 5)) & 0xFFFF
                    self.rr_counter = (self.rr_counter + 1) & 0xFFFF
                    if self.refractory_cnt > 0:
                        self.refractory_cnt -= 1

                curr_sign = 1 if eff_sample < 0 else 0
                if self.emg_win_cnt == 7:
                    self.emg_win_cnt = 0
                    self.zc_accum = 1 if (curr_sign != self.prev_sign) else 0
                else:
                    self.emg_win_cnt += 1
                    if curr_sign != self.prev_sign:
                        self.zc_accum = (self.zc_accum + 1) & 0xFFFF
                self.prev_sign = curr_sign

                self.eeg_energy_ema = (
                    self.eeg_energy_ema - (self.eeg_energy_ema >> 2) + (sample_delta_abs >> 2)
                ) & 0xFFFF

                self.feature_out = next_feature
                self.rr_or_zc_metric = next_metric

        return CycleTrace(
            cycle=self.active_cycles + self.gated_cycles,
            mode=eff_mode,
            sample=eff_sample,
            dsp_clk_en=dsp_clk_en,
            feature_out=self.feature_out,
            rr_or_zc_metric=self.rr_or_zc_metric,
            event_flag=self.event_flag,
            haptic_alert_pulse=self.haptic_alert_pulse,
        )

def generate_synthetic_clinical_streams() -> Tuple[List[int], List[int], List[int]]:
    ecg = [850] + [5] * 39 + [880] + [45 if i % 2 == 0 else 5 for i in range(9)] + [950] + [2] * 20
    emg = [2] * 20 + [520 if i % 2 == 0 else -520 for i in range(16)]
    eeg = [10] * 24 + [600 if i % 2 == 0 else -600 for i in range(16)]
    return ecg, emg, eeg

def run_benchmark() -> bool:
    print("=================================================================")
    print("  Biomedical Adaptive FPGA IP - Python Golden Model & Profiler")
    print("=================================================================")

    dut = BiomedicalAdaptiveIPModel()

    dut.step(0, 0, 0, 16, 256, bist_start=1)
    for _ in range(130):
        dut.step(0, 0, 0, 16, 256, bist_start=0)
        if dut.bist_done:
            break

    assert dut.bist_done == 1, "BIST failed to complete within 128 cycles"
    assert dut.bist_pass == 1, f"BIST MISR mismatch: got 0x{dut.misr_reg:04X}, expected 0x90E7"
    print(f"[PASS] Hardware LFSR/MISR BIST Signature Verified : 0x{dut.misr_reg:04X}")

    dut.reset()
    ecg_stream, emg_stream, eeg_stream = generate_synthetic_clinical_streams()

    ecg_alerts = 0
    for s in ecg_stream:
        tr = dut.step(1, s, mode_sel=0, wake_thresh=30, event_thresh=400)
        ecg_alerts += tr.event_flag

    emg_alerts = 0
    for s in emg_stream:
        tr = dut.step(1, s, mode_sel=1, wake_thresh=20, event_thresh=300)
        emg_alerts += tr.event_flag

    eeg_alerts = 0
    for s in eeg_stream:
        tr = dut.step(1, s, mode_sel=2, wake_thresh=15, event_thresh=350)
        eeg_alerts += tr.event_flag

    for _ in range(10):
        dut.step(0, 0, mode_sel=2, wake_thresh=15, event_thresh=350)

    total_cycles = dut.active_cycles + dut.gated_cycles
    power_saving_pct = (100.0 * dut.gated_cycles) / total_cycles

    assert ecg_alerts >= 1, "Failed to detect ECG PVC arrhythmia"
    assert emg_alerts >= 1, "Failed to detect EMG muscle fatigue trigger"
    assert eeg_alerts >= 1, "Failed to detect EEG seizure spike anomaly"
    assert power_saving_pct > 55.0, f"Clock-gating savings {power_saving_pct:.2f}% < 55.0%"

    print(f"[PASS] ECG Arrhythmia Alerts Triggered           : {ecg_alerts}")
    print(f"[PASS] EMG Muscle-Fatigue Triggers Asserted      : {emg_alerts}")
    print(f"[PASS] EEG Seizure/Spike Anomalies Detected      : {eeg_alerts}")
    print(
        f"[PASS] Dynamic Clock-Gating Switching Reduction  : {power_saving_pct:.2f}% "
        f"({dut.gated_cycles}/{total_cycles} cycles gated)"
    )

    if shutil.which("iverilog") and shutil.which("vvp"):
        print("-----------------------------------------------------------------")
        print("[INFO] Icarus Verilog detected. Running RTL co-simulation...")
        subprocess.run(
            ["iverilog", "-Wall", "-g2012", "-o", "sim_biomedical.vvp", "biomedical_adaptive_ip.v", "tb_biomedical_adaptive_ip.v"],
            check=True,
        )
        res = subprocess.run(["vvp", "sim_biomedical.vvp"], capture_output=True, text=True, check=True)
        print(res.stdout.strip())
        assert "OVERALL STATUS: PASS" in res.stdout, "RTL simulation did not report PASS"

    print("=================================================================")
    print("OVERALL BENCHMARK STATUS: PASS")
    print("=================================================================")
    return True

if __name__ == "__main__":
    success = run_benchmark()
    sys.exit(0 if success else 1)
