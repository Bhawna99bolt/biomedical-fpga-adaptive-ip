// Copyright (c) 2026 Bhawna Ahirwar | MIT License
// Testbench: tb_biomedical_adaptive_ip

`timescale 1ns / 1ps

module tb_biomedical_adaptive_ip;

    localparam CLK_PERIOD = 10;

    reg                 clk, rst_n, sample_valid, bist_start;
    reg  signed [15:0]  sample_in;
    reg  [1:0]          mode_sel;
    reg  [15:0]         wake_thresh, event_thresh;

    wire                bist_active, bist_done, bist_pass, dsp_clk_en, event_flag, haptic_alert_pulse;
    wire [15:0]         misr_signature, feature_out, rr_or_zc_metric;
    wire [31:0]         active_cycles, gated_cycles;

    integer errors, i, ecg_events, emg_events, eeg_events, haptic_pulses;
    reg     prev_haptic;
    real    power_saving_pct;

    biomedical_adaptive_ip #(
        .DATA_WIDTH      (16),
        .BIST_CYCLES     (128),
        .GOLDEN_MISR_SIG (16'h90E7),
        .ALERT_PULSE_LEN (8)
    ) dut (
        .clk                (clk),
        .rst_n              (rst_n),
        .sample_valid       (sample_valid),
        .sample_in          (sample_in),
        .mode_sel           (mode_sel),
        .wake_thresh        (wake_thresh),
        .event_thresh       (event_thresh),
        .bist_start         (bist_start),
        .bist_active        (bist_active),
        .bist_done          (bist_done),
        .bist_pass          (bist_pass),
        .misr_signature     (misr_signature),
        .dsp_clk_en         (dsp_clk_en),
        .event_flag         (event_flag),
        .haptic_alert_pulse (haptic_alert_pulse),
        .feature_out        (feature_out),
        .rr_or_zc_metric    (rr_or_zc_metric),
        .active_cycles      (active_cycles),
        .gated_cycles       (gated_cycles)
    );

    initial clk = 1'b0;
    always #(CLK_PERIOD / 2) clk = ~clk;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prev_haptic   <= 1'b0;
            haptic_pulses <= 0;
            ecg_events    <= 0;
            emg_events    <= 0;
            eeg_events    <= 0;
        end else begin
            prev_haptic <= haptic_alert_pulse;
            if (haptic_alert_pulse && !prev_haptic)
                haptic_pulses <= haptic_pulses + 1;
            if (event_flag && !bist_active) begin
                if (mode_sel == 2'b00) ecg_events <= ecg_events + 1;
                if (mode_sel == 2'b01) emg_events <= emg_events + 1;
                if (mode_sel == 2'b10) eeg_events <= eeg_events + 1;
            end
        end
    end

    task send_sample;
        input signed [15:0] val;
        begin
            @(negedge clk);
            sample_valid = 1'b1;
            sample_in    = val;
            @(posedge clk);
        end
    endtask

    initial begin
        $dumpfile("dump.vcd");
        $dumpvars(0, tb_biomedical_adaptive_ip);

        errors = 0;
        rst_n = 1'b0; sample_valid = 1'b0; sample_in = 16'sd0;
        mode_sel = 2'b00; wake_thresh = 16'd25; event_thresh = 16'd400; bist_start = 1'b0;

        $display("=================================================================");
        $display("  Biomedical Adaptive IP Core - Self-Checking RTL Verification");
        $display("=================================================================");

        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // TEST 1: Hardware LFSR/MISR BIST
        $display("[TEST 1] Running Hardware LFSR/MISR BIST (128 vectors)...");
        @(negedge clk); bist_start = 1'b1;
        @(posedge clk);
        @(negedge clk); bist_start = 1'b0;

        wait (bist_done == 1'b1);
        @(posedge clk); #1;
        $display("         MISR Signature = 0x%04H | bist_pass = %b", misr_signature, bist_pass);
        if (!bist_pass || (misr_signature !== 16'h90E7)) begin
            $display("FAIL: BIST MISR mismatch! Expected 0x90E7, got 0x%04H", misr_signature);
            errors = errors + 1;
        end else begin
            $display("PASS: Hardware BIST verified 100%% structural integrity.");
        end

        @(negedge clk); rst_n = 1'b0;
        repeat (3) @(posedge clk); rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // TEST 2: ECG Mode (2'b00) - Premature Beat (PVC) Arrhythmia Detection
        $display("[TEST 2] Testing ECG/HRV Mode (2'b00) + Clock-Gating Power Controller...");
        mode_sel = 2'b00; wake_thresh = 16'd30; event_thresh = 16'd400;
        send_sample(16'sd850);
        for (i = 0; i < 39; i = i + 1) send_sample(16'sd5);
        send_sample(16'sd880);
        for (i = 0; i < 9; i = i + 1)  send_sample(((i % 2) == 0) ? 16'sd45 : 16'sd5);
        send_sample(16'sd950);
        for (i = 0; i < 20; i = i + 1) send_sample(16'sd2);

        if (ecg_events < 1) begin
            $display("FAIL: Expected ECG arrhythmia event, got %0d", ecg_events);
            errors = errors + 1;
        end else begin
            $display("PASS: ECG Arrhythmia detected (events=%0d, last_RR=%0d).", ecg_events, rr_or_zc_metric);
        end

        // TEST 3: EMG Mode (2'b01)
        $display("[TEST 3] Testing EMG Mode (2'b01) MAV & Zero-Crossing Extractor...");
        mode_sel = 2'b01; wake_thresh = 16'd20; event_thresh = 16'd300;
        for (i = 0; i < 20; i = i + 1) send_sample(16'sd2);
        for (i = 0; i < 16; i = i + 1) send_sample(((i % 2) == 0) ? 16'sd520 : -16'sd520);

        if (emg_events < 1) begin
            $display("FAIL: Expected EMG muscle-fatigue event, got %0d", emg_events);
            errors = errors + 1;
        end else begin
            $display("PASS: EMG Muscle-Fatigue/Prosthetic Trigger asserted (MAV=%0d, ZC=%0d).", feature_out, rr_or_zc_metric);
        end

        // TEST 4: EEG Mode (2'b10)
        $display("[TEST 4] Testing EEG Mode (2'b10) Seizure/Anomaly Detector...");
        mode_sel = 2'b10; wake_thresh = 16'd15; event_thresh = 16'd350;
        for (i = 0; i < 24; i = i + 1) send_sample(16'sd10);
        for (i = 0; i < 16; i = i + 1) send_sample(((i % 2) == 0) ? 16'sd600 : -16'sd600);

        if (eeg_events < 1) begin
            $display("FAIL: Expected EEG seizure/anomaly event, got %0d", eeg_events);
            errors = errors + 1;
        end else begin
            $display("PASS: EEG Anomaly detected (Band Energy EMA=%0d).", feature_out);
        end

        // TEST 5: Power Telemetry & Haptic Pulse Verification
        @(negedge clk); sample_valid = 1'b0;
        repeat (10) @(posedge clk);

        power_saving_pct = (100.0 * gated_cycles) / (active_cycles + gated_cycles);
        $display("-----------------------------------------------------------------");
        $display("  Dynamic Power Telemetry: Active=%0d | Gated=%0d | Savings=%.2f%%",
                 active_cycles, gated_cycles, power_saving_pct);
        $display("  Closed-Loop Haptic Alert Pulses Generated: %0d", haptic_pulses);

        if (power_saving_pct < 55.0) begin
            $display("FAIL: Clock-gating savings below 55%% target (%.2f%%)", power_saving_pct);
            errors = errors + 1;
        end
        if (haptic_pulses < 3) begin
            $display("FAIL: Expected >= 3 haptic alert pulses, got %0d", haptic_pulses);
            errors = errors + 1;
        end

        $display("=================================================================");
        if (errors == 0) $display("OVERALL STATUS: PASS (All Architectural & DFT Assertions Passed)");
        else             $display("OVERALL STATUS: FAIL (%0d errors detected)", errors);
        $display("=================================================================");
        $finish;
    end
endmodule
