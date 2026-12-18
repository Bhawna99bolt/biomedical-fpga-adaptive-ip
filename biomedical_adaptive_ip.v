// Copyright (c) 2026 Bhawna Ahirwar | MIT License
// Module: biomedical_adaptive_ip
// Standard: IEEE 1364-2001 (Synthesizable Verilog-2001 RTL)

`timescale 1ns / 1ps

module biomedical_adaptive_ip #(
    parameter integer DATA_WIDTH      = 16,
    parameter integer BIST_CYCLES     = 128,
    parameter [15:0]  GOLDEN_MISR_SIG = 16'h90E7,
    parameter integer ALERT_PULSE_LEN = 8
)(
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire                         sample_valid,
    input  wire signed [DATA_WIDTH-1:0] sample_in,
    input  wire [1:0]                   mode_sel,
    input  wire [15:0]                  wake_thresh,
    input  wire [15:0]                  event_thresh,
    input  wire                         bist_start,
    output reg                          bist_active,
    output reg                          bist_done,
    output reg                          bist_pass,
    output wire [15:0]                  misr_signature,
    output wire                         dsp_clk_en,
    output reg                          event_flag,
    output reg                          haptic_alert_pulse,
    output reg  [15:0]                  feature_out,
    output reg  [15:0]                  rr_or_zc_metric,
    output reg  [31:0]                  active_cycles,
    output reg  [31:0]                  gated_cycles
);

    reg  [15:0] lfsr_reg, misr_reg;
    reg  [8:0]  bist_cnt;
    reg         bist_start_d;

    wire bist_start_pulse = bist_start & ~bist_start_d;
    wire lfsr_fb          = lfsr_reg[15] ^ lfsr_reg[13] ^ lfsr_reg[12] ^ lfsr_reg[10];

    wire                         eff_valid  = bist_active ? 1'b1 : sample_valid;
    wire signed [DATA_WIDTH-1:0] eff_sample = bist_active ? $signed(lfsr_reg) : sample_in;
    wire [1:0]                   eff_mode   = bist_active ? bist_cnt[1:0] : mode_sel;
    wire [15:0]                  eff_wake   = bist_active ? 16'd16 : wake_thresh;
    wire [15:0]                  eff_ethr   = bist_active ? 16'd256 : event_thresh;

    assign misr_signature = misr_reg;

    reg signed [DATA_WIDTH-1:0] prev_sample;
    reg                         awake_hold;

    wire signed [DATA_WIDTH:0] sample_diff_signed =
        {eff_sample[DATA_WIDTH-1], eff_sample} - {prev_sample[DATA_WIDTH-1], prev_sample};
    wire [DATA_WIDTH:0] sample_delta_abs =
        sample_diff_signed[DATA_WIDTH] ? (~sample_diff_signed + 1'b1) : sample_diff_signed;

    wire wake_trigger = eff_valid && ((sample_delta_abs[15:0] >= eff_wake) || bist_active);
    assign dsp_clk_en = wake_trigger || awake_hold || bist_active;

    reg en_latch;
    wire gated_clk;
    always @(*) begin
        if (!clk) en_latch = dsp_clk_en | (~rst_n);
    end
    assign gated_clk = clk & en_latch;

    wire [15:0] abs_sample = eff_sample[DATA_WIDTH-1] ? (~eff_sample + 1'b1) : eff_sample;

    reg [15:0] pipe_0, pipe_1, pipe_2, pipe_3, pipe_4, pipe_5, pipe_6, pipe_7;
    wire [18:0] win_sum_8 = {3'b000, pipe_0} + {3'b000, pipe_1} + {3'b000, pipe_2} + {3'b000, pipe_3} +
                            {3'b000, pipe_4} + {3'b000, pipe_5} + {3'b000, pipe_6} + {3'b000, pipe_7};
    wire [15:0] win_mav_8 = win_sum_8[18:3];

    reg [15:0] ecg_peak_env, rr_counter, last_rr_interval;
    reg [3:0]  refractory_cnt;
    reg        prev_sign;
    reg [15:0] zc_accum;
    reg [3:0]  emg_win_cnt;
    reg [15:0] eeg_energy_ema;
    reg [15:0] next_feature, next_metric;
    reg        next_event;

    always @(*) begin
        next_feature = feature_out;
        next_metric  = rr_or_zc_metric;
        next_event   = 1'b0;
        case (eff_mode)
            2'b00: begin
                next_feature = ecg_peak_env;
                next_metric  = last_rr_interval;
                if ((abs_sample > ecg_peak_env) && (abs_sample > eff_ethr) && (refractory_cnt == 4'd0))
                    next_event = ((rr_counter < 16'd16) || (rr_counter > 16'd120));
            end
            2'b01: begin
                next_feature = win_mav_8;
                next_metric  = zc_accum;
                if ((win_mav_8 >= eff_ethr) && (zc_accum >= 16'd2)) next_event = 1'b1;
            end
            2'b10: begin
                next_feature = eeg_energy_ema;
                next_metric  = sample_delta_abs[15:0];
                if (eeg_energy_ema >= eff_ethr) next_event = 1'b1;
            end
            default: begin
                next_feature = win_mav_8 ^ sample_delta_abs[15:0];
                next_metric  = ecg_peak_env;
                next_event   = (win_mav_8 >= eff_ethr);
            end
        endcase
    end

    reg [3:0] alert_timer;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bist_start_d <= 1'b0; bist_active <= 1'b0; bist_done <= 1'b0; bist_pass <= 1'b0;
            bist_cnt <= 9'd0; lfsr_reg <= 16'hACE1; misr_reg <= 16'h0000;
            prev_sample <= 16'sd0; awake_hold <= 1'b0;
            active_cycles <= 32'd0; gated_cycles <= 32'd0;
            event_flag <= 1'b0; haptic_alert_pulse <= 1'b0; alert_timer <= 4'd0;
        end else begin
            bist_start_d <= bist_start;
            if (eff_valid) begin
                prev_sample <= eff_sample;
                awake_hold  <= wake_trigger;
            end else begin
                awake_hold  <= 1'b0;
            end

            if (dsp_clk_en) active_cycles <= active_cycles + 32'd1;
            else            gated_cycles  <= gated_cycles + 32'd1;

            if (bist_start_pulse && !bist_active) begin
                bist_active <= 1'b1; bist_done <= 1'b0; bist_pass <= 1'b0;
                bist_cnt <= 9'd0; lfsr_reg <= 16'hACE1; misr_reg <= 16'h0000;
            end else if (bist_active) begin
                lfsr_reg <= {lfsr_reg[14:0], lfsr_fb};
                misr_reg <= {misr_reg[14:0], misr_reg[15] ^ misr_reg[13] ^ misr_reg[12] ^ misr_reg[10]} ^
                            feature_out ^ rr_or_zc_metric ^ {15'd0, event_flag};
                if (bist_cnt == (BIST_CYCLES - 1)) begin
                    bist_active <= 1'b0;
                    bist_done   <= 1'b1;
                    bist_pass   <= ({misr_reg[14:0], misr_reg[15] ^ misr_reg[13] ^ misr_reg[12] ^ misr_reg[10]} ^
                                    feature_out ^ rr_or_zc_metric ^ {15'd0, event_flag}) == GOLDEN_MISR_SIG;
                end else begin
                    bist_cnt <= bist_cnt + 9'd1;
                end
            end

            if (dsp_clk_en && eff_valid) begin
                event_flag <= next_event;
                if (next_event && !bist_active) begin
                    haptic_alert_pulse <= 1'b1;
                    alert_timer        <= ALERT_PULSE_LEN[3:0] - 4'd1;
                end else if (alert_timer > 4'd0) alert_timer <= alert_timer - 4'd1;
                else haptic_alert_pulse <= 1'b0;
            end else if (alert_timer > 4'd0) alert_timer <= alert_timer - 4'd1;
            else begin
                haptic_alert_pulse <= 1'b0;
                event_flag         <= 1'b0;
            end
        end
    end

    always @(posedge gated_clk or negedge rst_n) begin
        if (!rst_n || bist_start_pulse) begin
            pipe_0 <= 0; pipe_1 <= 0; pipe_2 <= 0; pipe_3 <= 0;
            pipe_4 <= 0; pipe_5 <= 0; pipe_6 <= 0; pipe_7 <= 0;
            ecg_peak_env <= 16'd64; rr_counter <= 16'd40; last_rr_interval <= 16'd40;
            refractory_cnt <= 4'd0; prev_sign <= 1'b0; zc_accum <= 16'd0;
            emg_win_cnt <= 4'd0; eeg_energy_ema <= 16'd0;
            feature_out <= 16'd0; rr_or_zc_metric <= 16'd0;
        end else if (eff_valid) begin
            pipe_0 <= abs_sample; pipe_1 <= pipe_0; pipe_2 <= pipe_1; pipe_3 <= pipe_2;
            pipe_4 <= pipe_3; pipe_5 <= pipe_4; pipe_6 <= pipe_5; pipe_7 <= pipe_6;

            if ((abs_sample > ecg_peak_env) && (abs_sample > eff_ethr) && (refractory_cnt == 4'd0)) begin
                ecg_peak_env     <= abs_sample - (abs_sample >> 3);
                last_rr_interval <= rr_counter;
                rr_counter       <= 16'd1;
                refractory_cnt   <= 4'd8;
            end else begin
                if (ecg_peak_env > 16'd32) ecg_peak_env <= ecg_peak_env - (ecg_peak_env >> 5);
                rr_counter <= rr_counter + 16'd1;
                if (refractory_cnt > 4'd0) refractory_cnt <= refractory_cnt - 4'd1;
            end

            if (emg_win_cnt == 4'd7) begin
                emg_win_cnt <= 4'd0;
                zc_accum    <= (eff_sample[DATA_WIDTH-1] != prev_sign) ? 16'd1 : 16'd0;
            end else begin
                emg_win_cnt <= emg_win_cnt + 4'd1;
                if (eff_sample[DATA_WIDTH-1] != prev_sign) zc_accum <= zc_accum + 16'd1;
            end
            prev_sign <= eff_sample[DATA_WIDTH-1];

            eeg_energy_ema  <= eeg_energy_ema - (eeg_energy_ema >> 2) + (sample_delta_abs[15:0] >> 2);
            feature_out     <= next_feature;
            rr_or_zc_metric <= next_metric;
        end
    end
endmodule
