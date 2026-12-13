//============================================================================
//
//  TaitoZ80: arcade hardware for MiSTer
//  Copyright (C) 2026 Rodimus
//
//  Top level from the RodimusCoresMaster template (Konami82 / Pac-Man lineage, MikeJ / Sorgelig)
//
//  Permission is hereby granted, free of charge, to any person obtaining a
//  copy of this software and associated documentation files (the "Software"),
//  to deal in the Software without restriction, including without limitation
//  the rights to use, copy, modify, merge, publish, distribute, sublicense,
//  and/or sell copies of the Software, and to permit persons to whom the
//  Software is furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
//  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
//  DEALINGS IN THE SOFTWARE.
//
//============================================================================

module emu
(
    `include "sys/emu_ports.vh"
);

wire        CLK_SYS;
wire        locked;
wire [127:0] status;
wire  [1:0] buttons;
wire        forced_scandoubler;
wire [10:0] ps2_key;
wire        ioctl_download;
wire        ioctl_upload;
wire        ioctl_upload_req;
wire  [7:0] ioctl_din;
wire        ioctl_wr;
wire  [7:0] ioctl_index;
wire [26:0] ioctl_addr27;
wire [24:0] ioctl_addr = ioctl_addr27[24:0];
wire  [7:0] ioctl_dout;
wire [15:0] joystick_0, joystick_1, joystick_2, joystick_3;
wire [15:0] joystick_r_analog_0, joystick_r_analog_1, joystick_r_analog_2, joystick_r_analog_3;
wire [15:0] joystick_l_analog_0, joystick_l_analog_1;
wire  [8:0] spinner_0;
wire  [7:0] paddle_0;
wire [24:0] ps2_mouse;
wire [21:0] gamma_bus;
wire        direct_video;
wire        video_rotated;
wire        pause_cpu;
wire        hblank, vblank;

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;

assign VGA_F1 = 0;
assign VGA_SCALER = 0;
assign VGA_DISABLE = 0;
assign FB_FORCE_BLANK = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

wire signed [15:0] audio_l, audio_r;
assign AUDIO_L = pause_cpu ? 16'd0 : audio_l;
assign AUDIO_R = pause_cpu ? 16'd0 : audio_r;
assign AUDIO_S = 1;
assign AUDIO_MIX = 0;

assign LED_DISK  = 0;
assign LED_POWER = 0;
assign LED_USER  = ioctl_download;
assign BUTTONS = 0;

reg [7:0] game_var    = 8'd0;
wire is_bug = game_var == 8'd6;      // buggychl board: wheel + pedal
wire is_bev = game_var == 8'd5;      // bigevglf board: trackballs
wire is_nyc = game_var == 8'd8;      // nycaptor board: light gun
reg [7:0] game_flags  = 8'h90;
reg [7:0] core_byte   = 8'd0;
reg [7:0] game_flags2 = 8'd0;
localparam int    NP     = 8;                  // input port slots: 6, or 8 with tools/gen_mra.py PORT_SLOTS = 8
localparam [24:0] DIP_AT = 25'd4 + NP[24:0];   // game-ID block: idle bytes at 4, then DIP selects, input map, core bytes
localparam [24:0] MAP_AT = DIP_AT + NP[24:0];
localparam [24:0] CFG_AT = MAP_AT + {NP[21:0], 3'b000};
reg [6:0] in_map[NP*8];
reg [7:0] port_idle[8] = '{8'hFF,8'hFF,8'hFF,8'hFF,8'hFF,8'h00,8'hFF,8'hFF};
reg [7:0] port_dip[8]  = '{8'h80,8'h80,8'h80,8'h80,8'h80,8'h80,8'h80,8'h80};
wire [5:0] map_idx  = ioctl_addr[5:0] - MAP_AT[5:0];
wire [2:0] idle_idx = ioctl_addr[2:0] - 3'd4;
wire [2:0] dip_idx  = ioctl_addr[2:0] - DIP_AT[2:0];

always @(posedge CLK_SYS) begin
    if (ioctl_wr && ioctl_index == 8'd1) begin
        if (ioctl_addr == 25'd0) game_var    <= ioctl_dout;
        if (ioctl_addr == 25'd1) game_flags  <= ioctl_dout;
        if (ioctl_addr == 25'd2) core_byte   <= ioctl_dout;
        if (ioctl_addr == 25'd3) game_flags2 <= ioctl_dout;
        if (ioctl_addr >= 25'd4  && ioctl_addr < DIP_AT) port_idle[idle_idx] <= ioctl_dout;
        if (ioctl_addr >= DIP_AT && ioctl_addr < MAP_AT) port_dip[dip_idx]   <= ioctl_dout;
        if (ioctl_addr >= MAP_AT && ioctl_addr < CFG_AT) in_map[map_idx] <= ioctl_dout[6:0];
    end
end

wire game_vert = game_flags[4];
wire [15:0] hs_address;
wire  [7:0] hs_data_in;
wire  [7:0] hs_data_out;
wire        hs_write_enable;
wire        hs_access_read;
wire        hs_access_write;
wire        hs_pause;
wire        hs_configured;
wire turned    = game_vert ^ status[12];

wire [1:0] ar = status[9:8];

wire        art_fb;
wire        art_wait, art_avail;
wire        rom_wait;
wire [11:0] art_cw, art_ch;
assign VIDEO_ARX = (!ar) ? (art_fb ? art_cw : turned ? 12'd3 : 12'd4) : (ar - 1'd1);
assign VIDEO_ARY = (!ar) ? (art_fb ? art_ch : turned ? 12'd4 : 12'd3) : 12'd0;

`include "build_id.v"
localparam CONF_STR = {
	"TAITOZ80;;",
	"P1,Video Options;",
	"P1O89,Aspect Ratio,Original,Full screen,[ARC1],[ARC2];",
	"H4P1OC,Orientation,Vert,Horz;",
	"H5P1OC,Orientation,Horz,Vert;",
	"P1OM,Flip Screen,Off,On;",
	"P1O[40:37],H Position (CRT),0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
	"P1O[44:41],V Position (CRT),0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
	"P1OGI,Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;",
	"-;",
	"H8P2,Game Options;",
	"H6P2O[47:46],Steering,D-pad,Analog stick/wheel,Paddle;",
	"H6P2O[62:59],Steering Sensitivity,1.0x,0.75x,0.5x,0.25x,0.125x,1.25x,1.5x,2.0x,2.5x,3.0x,3.5x,4.0x,5.0x,6.0x,7.0x,8.0x;",
	"H6P2O[27],Steering direction,Normal,Reversed;",
	"H6P2O[28],Pedals,Digital buttons,Analog;",
	"H6P2O[29],Pedal axis,Left stick Y,Right stick Y;",
	"H6P2-,Spinner and mouse always steer;",
	"H6P2-,Analog pedal: up = gas;",
	"H7P2O[35:32],Trackball Speed,1.0x,0.75x,0.5x,0.25x,0.125x,1.25x,1.5x,2.0x,2.5x,3.0x,3.5x,4.0x,5.0x,6.0x,7.0x,8.0x;",
	"H3P2-,Artwork (MAME layout views);",
	"H3P2O[52:49],View,Off,View 1,View 2,View 3,View 4,View 5,View 6,View 7,View 8,View 9,View 10,View 11,View 12,View 13,View 14,View 15;",
	"H3P2O[53],Backdrop,On,Off;",
	"H3P2O[54],Overlay,On,Off;",
	"H3P2O[55],Bezel,On,Off;",
	"H3P2O[58],Control Panel,On,Off;",
	"H3P2O[56],Side Art,On,Off;",
	"H3P2O[57],Zoom to Screen,Off,On;",
	"H8-;",
	"P3,Pause Options;",
	"P3OJ,Pause when OSD is open,On,Off;",
	"P3OK,Dim video after 10s,On,Off;",
	"-;",
	"P4,High Score Options;",
	"P4OL,Autosave Hiscores,Off,On;",
	"-;",
	"DIP;",
	"-;",
	"R0,Reset;",
	"J1,Button 1,Button 2,Button 3,Button 4,Coin,Start 1P,Start 2P,Pause,Button 5,Button 6,Rack Test;",
	"jn,A,B,X,Y,Select,Start,R,L;",
	"V,v",`BUILD_DATE
};

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(CLK_SYS),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(gamma_bus),
	.direct_video(direct_video),
	.video_rotated(video_rotated),

	.forced_scandoubler(forced_scandoubler),

	.buttons(buttons),
	.status(status),
	.status_menumask({~art_avail && !is_bug && !is_bev, !is_bev, !is_bug, game_vert, ~game_vert, ~art_avail, 1'b1,
	                  ~art_avail, direct_video}),

	.ioctl_download(ioctl_download),
	.ioctl_upload(ioctl_upload),
	.ioctl_upload_req(ioctl_upload_req),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr27),
	.ioctl_dout(ioctl_dout),
	.ioctl_din(ioctl_din),
	.ioctl_index(ioctl_index),
	.ioctl_wait(art_wait | rom_wait),

	.joystick_0(joystick_0),
	.joystick_1(joystick_1),
	.joystick_2(joystick_2),
	.joystick_3(joystick_3),
	.joystick_l_analog_0(joystick_l_analog_0),
	.joystick_l_analog_1(joystick_l_analog_1),
	.spinner_0(spinner_0),
	.paddle_0(paddle_0),
	.ps2_mouse(ps2_mouse),
	.joystick_r_analog_0(joystick_r_analog_0),
	.joystick_r_analog_1(joystick_r_analog_1),
	.joystick_r_analog_2(joystick_r_analog_2),
	.joystick_r_analog_3(joystick_r_analog_3),
	.ps2_key(ps2_key)
);

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(CLK_SYS),
	.locked(locked)
);

wire reset = RESET | status[0] | buttons[1] | ioctl_download | ~locked;

wire [12:0] kb;
/* verilator lint_off PINCONNECTEMPTY */
ctl_keyboard keyboard(.clk(CLK_SYS), .ps2_key(ps2_key), .pause(pause_cpu), .kb(kb), .kbx());
/* verilator lint_on PINCONNECTEMPTY */

wire [3:0] dir1_raw = {joystick_0[3] | kb[0], joystick_0[2] | kb[1], joystick_0[1] | kb[2], joystick_0[0] | kb[3]};
wire [3:0] dir2_raw = joystick_1[3:0];
wire [3:0] dir1, dir2, dir3, dir4;

ctl_joy4way joy4way_1(.clk(CLK_SYS), .en(game_flags[0]), .in(dir1_raw), .out(dir1));
ctl_joy4way joy4way_2(.clk(CLK_SYS), .en(game_flags[0]), .in(dir2_raw), .out(dir2));
ctl_joy4way joy4way_3(.clk(CLK_SYS), .en(game_flags[0]), .in(joystick_2[3:0]), .out(dir3));
ctl_joy4way joy4way_4(.clk(CLK_SYS), .en(game_flags[0]), .in(joystick_3[3:0]), .out(dir4));

wire m_pause = joystick_0[11] | kb[12];

wire coin1, coin2, coin3, coin4;
ctl_coin_impulse #(.PAUSE_MODE(1)) coin_imp1(.clk(CLK_SYS), .pause(pause_cpu), .vblank(vblank), .en(game_flags[2]),
                           .coin_raw(joystick_0[8] | kb[8]), .coin(coin1));
ctl_coin_impulse #(.PAUSE_MODE(1)) coin_imp2(.clk(CLK_SYS), .pause(pause_cpu), .vblank(vblank), .en(game_flags[2]),
                           .coin_raw(joystick_1[8] | kb[9]), .coin(coin2));
ctl_coin_impulse #(.PAUSE_MODE(1)) coin_imp3(.clk(CLK_SYS), .pause(pause_cpu), .vblank(vblank), .en(game_flags[2]),
                           .coin_raw(joystick_2[8]), .coin(coin3));
ctl_coin_impulse #(.PAUSE_MODE(1)) coin_imp4(.clk(CLK_SYS), .pause(pause_cpu), .vblank(vblank), .en(game_flags[2]),
                           .coin_raw(joystick_3[8]), .coin(coin4));

wire rack_btn = joystick_0[14] | joystick_1[14];
wire rack_tog;
ctl_toggle rack_toggle(.clk(CLK_SYS), .clear(ioctl_download), .btn(rack_btn), .pause(pause_cpu), .q(rack_tog));

wire [3:0] rstick0, rstick1, rstick2, rstick3;
ctl_stick_dirs #(.MODE(0), .THRESH(7'd48)) rstick_0(.stick(joystick_r_analog_0), .dir(rstick0));
ctl_stick_dirs #(.MODE(0), .THRESH(7'd48)) rstick_1(.stick(joystick_r_analog_1), .dir(rstick1));
ctl_stick_dirs #(.MODE(0), .THRESH(7'd48)) rstick_2(.stick(joystick_r_analog_2), .dir(rstick2));
ctl_stick_dirs #(.MODE(0), .THRESH(7'd48)) rstick_3(.stick(joystick_r_analog_3), .dir(rstick3));

// Analog controls (controllers.sv): buggychl wheel (IPT_DIAL, read d608) + pedal (IPT_PEDAL 0-FF, d609 bits 7-4),
// bigevglf trackballs P1 / P2 (IPT_TRACKBALL X / Y, sub ports 02 / 03; Y reversed as the driver's PORT_REVERSE).
// Wheel: ctl_steer RATE 1 (a stick on a relative dial turns at a rate). Pedal: button 1 or D-pad up ramp by the driver's
// key delta (15 per frame) to its maximum (FF), or one stick axis (up = gas). Trackball: mouse (P1), stick / D-pad
// (P1 / P2), mouse x 0.25 and keys 3 counts per frame (driver: sensitivity 30 %, key delta 10).
// OSD speed (fleet 16 steps, 0.125x-8x, 0 = 1.0x = the earlier default): Steering Sensitivity status[62:59] (ctl_steer SENS4),
// Trackball Speed status[35:32] for both trackballs (osd_sens / sens_fast; the 3-step speed input held at Normal).
// The earlier options' bits [26:24] / [31:30] stay unused (old saved settings do not carry a new meaning).
wire       a_mouse_ev;
wire [9:0] a_mouse_dx, a_mouse_dy;
wire [2:0] a_mouse_btn;
ctl_mouse a_mouse(.clk(CLK_SYS), .ps2_mouse(ps2_mouse), .ev(a_mouse_ev), .dx(a_mouse_dx), .dy(a_mouse_dy), .btn(a_mouse_btn));
wire a_tick;
ctl_tick #(.MODE(0)) a_frame_tick(.clk(CLK_SYS), .pause(pause_cpu), .vblank(vblank), .period(18'd0), .tick(a_tick));

wire [7:0] bug_wheel;
ctl_steer #(.RATE(1'b1), .SENS4(1'b1)) a_steer
(
	.clk(CLK_SYS), .reset(reset), .pause(pause_cpu), .mode(status[47:46]), .sensitivity(status[61:59]), .sens_fast(status[62]),
	.reverse(~status[27]), .left(dir1_raw[1]), .right(dir1_raw[0]), .spinner(spinner_0), .mouse_ev(a_mouse_ev),
	.mouse_dx(a_mouse_dx), .analog_x(joystick_l_analog_0[7:0]), .paddle(paddle_0), .steer_pos(bug_wheel)
);

wire       pedal_analog = status[28];
wire [7:0] bug_pedal;
/* verilator lint_off PINCONNECTEMPTY */
ctl_pedal #(.FULL(8'hFF), .RAMP(8'd15), .DZ(8'd8), .PAUSE_MODE(1)) a_pedal
(
	.clk(CLK_SYS), .pause(pause_cpu), .tick(a_tick), .accel_btn((pedal_analog ? 1'b0 : dir1_raw[3]) | joystick_0[4] | kb[4]),
	.brake_btn(1'b0), .analog_en(pedal_analog), .axis(status[29] ? joystick_r_analog_0[15:8] : joystick_l_analog_0[15:8]),
	.accel(bug_pedal), .brake()
);
/* verilator lint_on PINCONNECTEMPTY */

wire [7:0] tb1x, tb1y, tb2x, tb2y;
/* verilator lint_off PINCONNECTEMPTY */
ctl_trackball #(.CW(12), .OUT_W(8), .MOUSE_SH(0), .SPIN_SH(0), .STICK_RSH(3), .DPAD_STEP(6), .DZ(12), .LIVE_ANY(0)) a_tb1
(
	.clk(CLK_SYS), .reset(reset), .pause(pause_cpu), .rev(2'b10), .unit_sh(2'd1), .base_sh(4'd2), .speed(2'd0), .osd_sens(status[34:32]), .sens_fast(status[35]),
	.mouse_ev(a_mouse_ev), .mouse_dx(a_mouse_dx), .mouse_dy(a_mouse_dy), .spinner(9'd0), .quad_ce(2'b00),
	.quad_dir(2'b00), .tick(a_tick), .stick_en(1'b1), .stick(joystick_l_analog_0), .dpad(dir1_raw),
	.x(tb1x), .y(tb1y), .dir()
);
ctl_trackball #(.CW(12), .OUT_W(8), .MOUSE_SH(0), .SPIN_SH(0), .STICK_RSH(3), .DPAD_STEP(6), .DZ(12), .LIVE_ANY(0)) a_tb2
(
	.clk(CLK_SYS), .reset(reset), .pause(pause_cpu), .rev(2'b10), .unit_sh(2'd1), .base_sh(4'd2), .speed(2'd0), .osd_sens(status[34:32]), .sens_fast(status[35]),
	.mouse_ev(1'b0), .mouse_dx(10'd0), .mouse_dy(10'd0), .spinner(9'd0), .quad_ce(2'b00),
	.quad_dir(2'b00), .tick(a_tick), .stick_en(1'b1), .stick(joystick_l_analog_1), .dpad(dir2_raw),
	.x(tb2x), .y(tb2y), .dir()
);
/* verilator lint_on PINCONNECTEMPTY */

// Light gun (nycaptor, colt, cyclshtg, bronx): crosshair moved by the mouse, the left stick or the D-pad
// (ctl_gun_cursor), in the player's view: 256 x 224 for the horizontal sets, 224 x 256 for the turned ones (the board
// turns it into picture coordinates). Trigger = P1 Button 1, plus the left mouse button on these sets.
wire [7:0] gun_hx, gun_hy, gun_vx, gun_vy;
ctl_gun_cursor #(.XMAX(8'd255), .YMAX(8'd223), .X0(8'd128), .Y0(8'd112)) a_gun_h
(
	.clk(CLK_SYS), .pause(pause_cpu), .tick(a_tick), .flip(status[22]), .mouse_ev(a_mouse_ev), .mouse_dx(a_mouse_dx),
	.mouse_dy(a_mouse_dy), .stick(joystick_l_analog_0), .dpad(dir1_raw), .x(gun_hx), .y(gun_hy)
);
ctl_gun_cursor #(.XMAX(8'd223), .YMAX(8'd255), .X0(8'd112), .Y0(8'd128)) a_gun_v
(
	.clk(CLK_SYS), .pause(pause_cpu), .tick(a_tick), .flip(status[22]), .mouse_ev(a_mouse_ev), .mouse_dx(a_mouse_dx),
	.mouse_dy(a_mouse_dy), .stick(joystick_l_analog_0), .dpad(dir1_raw), .x(gun_vx), .y(gun_vy)
);
wire [15:0] gun_pos = game_vert ? {gun_vy, gun_vx} : {gun_hy, gun_hx};

wire [35:0] ctl36_ids, ctl36;
assign ctl36 = ctl36_ids | {30'd0, is_nyc & a_mouse_btn[0], 5'd0};
ctl_ids ids(.joy0(joystick_0), .joy1(joystick_1), .kb(kb), .dir1(dir1), .dir2(dir2),
            .coin1(coin1), .coin2(coin2), .coin3(coin3), .ctl(ctl36_ids));
wire [22:0] ctl34;
ctl_ids34 ids34(.joy2(joystick_2), .joy3(joystick_3), .dir3(dir3), .dir4(dir4), .coin4(coin4), .ctl(ctl34));
wire [7:0] ctlrs34;
ctl_rstick34 rstick34(.joy2(joystick_2), .joy3(joystick_3), .rdir3(rstick2), .rdir4(rstick3), .ctl(ctlrs34));
wire [127:0] ctl =
{
	33'd0,
	ctlrs34,
	ctl34,
	14'd0,
	joystick_1[5]  | rstick1[1],
	joystick_1[4]  | rstick1[0],
	joystick_0[5]  | rstick0[1],
	joystick_0[4]  | rstick0[0],
	joystick_1[13] | rstick1[3],
	joystick_1[12] | rstick1[2],
	joystick_1[7]  | rstick1[1],
	joystick_1[6]  | rstick1[0],
	joystick_0[13] | rstick0[3],
	joystick_0[12] | rstick0[2],
	joystick_0[7]  | rstick0[1],
	joystick_0[6]  | rstick0[0],
	rack_tog,
	rack_btn,
	ctl36
};

reg [7:0] dip_sw[8] = '{8'hFF,8'hFF,8'hFF,8'hFF,8'h00,8'h00,8'h00,8'h00};
always @(posedge CLK_SYS) begin
	if (ioctl_wr && (ioctl_index == 8'd254) && !ioctl_addr[24:3])
		dip_sw[ioctl_addr[2:0]] <= ioctl_dout;
end

wire [NP*8-1:0]  port_idle_flat, port_sel_flat, in_ports;
wire [63:0]      dip_bytes_flat;
wire [NP*64-1:0] in_map_flat;
genvar gi;
generate
	for (gi = 0; gi < NP; gi = gi + 1) begin : g_port
		assign port_idle_flat[gi*8 +: 8] = port_idle[gi];
		assign port_sel_flat[gi*8 +: 8]  = port_dip[gi];
	end
	for (gi = 0; gi < 8; gi = gi + 1) begin : g_dip
		assign dip_bytes_flat[gi*8 +: 8] = dip_sw[gi];
	end
	for (gi = 0; gi < NP*8; gi = gi + 1) begin : g_map
		assign in_map_flat[gi*8 +: 8] = {1'b0, in_map[gi]};
	end
endgenerate
ctl_port_map #(.NP(NP), .IDW(7), .BASE_MODE(1)) port_map
(
	.clk(CLK_SYS), .idle(port_idle_flat), .in_map(in_map_flat), .dips(32'd0), .port_sel(port_sel_flat),
	.dip_bytes(dip_bytes_flat), .dip_bit({NP*24{1'b0}}), .ctl(ctl), .ovr_mask({NP*8{1'b0}}), .ovr_val({NP*8{1'b0}}),
	.ports(in_ports)
);

wire [23:0] rgb_out;
pause #(8,8,8,48) pause
(
	.*,
	.clk_sys(CLK_SYS),
	.user_button(m_pause),
	.pause_request(hs_pause),
	.options(~status[20:19])
);

wire hs, vs;
wire [7:0] r, g, b;
wire ce_pix;
wire        bd_hs, bd_vs, bd_hbl, bd_vbl;
wire  [7:0] bd_r, bd_g, bd_b;

wire        a_busy, a_dout_ready;
wire [63:0] a_dout;
wire        art_run, art_ddr;
wire [31:0] art_fb_base;
wire  [7:0] art_burstcnt, art_be;
wire [28:0] art_addr;
wire [63:0] art_din;
wire        art_rd, art_we, art_clk;
artwork #(.IDX(8'd5)) artwork
(
	.clk(CLK_SYS),
	.sel(status[52:49]), .layer_off({status[58], status[55:53]}), .side_off(status[56]), .zoom(status[57]),
	.crt_flip(status[22]), .hdmi_flip(1'b0), .turn(status[12]), .avail(art_avail),
	.hdmi_w(HDMI_WIDTH), .hdmi_h(HDMI_HEIGHT),
	.ioctl_download(ioctl_download), .ioctl_index(ioctl_index), .ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr27), .ioctl_dout(ioctl_dout), .ioctl_wait(art_wait),
	.ce_pix(ce_pix),
	.hs_in(bd_hs), .vs_in(bd_vs), .hblank_in(bd_hbl), .vblank_in(bd_vbl), .rgb_in({bd_r, bd_g, bd_b}),
	.hs_out(hs), .vs_out(vs), .hblank_out(hblank), .vblank_out(vblank), .rgb_out({r, g, b}),
	.running(art_run), .ddr_owner(art_ddr), .canvas_w(art_cw), .canvas_h(art_ch),
	.fb_base(art_fb_base), .fb_vbl(FB_VBL),
	.DDRAM_CLK(art_clk), .DDRAM_BUSY(a_busy), .DDRAM_BURSTCNT(art_burstcnt), .DDRAM_ADDR(art_addr),
	.DDRAM_DOUT(a_dout), .DDRAM_DOUT_READY(a_dout_ready), .DDRAM_RD(art_rd),
	.DDRAM_DIN(art_din), .DDRAM_BE(art_be), .DDRAM_WE(art_we)
);
assign art_fb = art_run & ~direct_video;

wire rotate_ccw = ~game_flags[7];
wire no_rotate  = ~turned | direct_video;
wire flip       = 1'b0;
wire        sr_fb_en, sr_clk, sr_rd, sr_we;
wire  [4:0] sr_fb_format;
wire [11:0] sr_fb_w, sr_fb_h;
wire [31:0] sr_fb_base;
wire [13:0] sr_fb_stride;
wire  [7:0] sr_burstcnt, sr_be;
wire [28:0] sr_addr;
wire [63:0] sr_din;
screen_rotate screen_rotate
(
	.*,
	.FB_EN(sr_fb_en), .FB_FORMAT(sr_fb_format), .FB_WIDTH(sr_fb_w), .FB_HEIGHT(sr_fb_h),
	.FB_BASE(sr_fb_base), .FB_STRIDE(sr_fb_stride),
	.DDRAM_CLK(sr_clk), .DDRAM_BURSTCNT(sr_burstcnt), .DDRAM_ADDR(sr_addr), .DDRAM_DIN(sr_din),
	.DDRAM_BE(sr_be), .DDRAM_WE(sr_we), .DDRAM_RD(sr_rd)
);

assign FB_EN     = art_fb | sr_fb_en;
assign FB_FORMAT = art_fb ? 5'b00110  : sr_fb_format;
assign FB_WIDTH  = art_fb ? art_cw    : sr_fb_w;
assign FB_HEIGHT = art_fb ? art_ch    : sr_fb_h;
assign FB_BASE   = art_fb ? art_fb_base : sr_fb_base;
assign FB_STRIDE = art_fb ? 14'd8192  : sr_fb_stride;

// DDR3: game ROM store (ddr_rom, index-0 mirror), artwork and screen_rotate share the DDRAM port through ddr_arb
wire        rom_req, rom_rdy;
wire [24:0] rom_addr;
wire [63:0] rom_q;
wire        ram_we, ram_wbusy;                 // bev frame buffer writes (ddr_rom RAM_WR port)
wire [24:0] ram_addr;
wire [63:0] ram_din;
wire  [7:0] ram_be;
wire        g_rd, g_we, g_busy, g_dout_ready;
wire [28:0] g_addr;
wire [63:0] g_din, g_dout;
wire  [7:0] g_be, g_burstcnt;
/* verilator lint_off PINCONNECTEMPTY */
ddr_rom #(.ROW_INFL(16), .RAM_WR(1'b1)) ddr_rom
(
	.clk(CLK_SYS),
	.ioctl_download(ioctl_download), .ioctl_wr0(ioctl_wr & (ioctl_index == 8'd0)), .ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout), .ioctl_wait(rom_wait),
	.row_req(rom_req), .row_addr(rom_addr), .row_q(rom_q), .row_rdy(rom_rdy),
	.byte_en(1'b0), .byte_addr(25'd0), .byte_q(), .byte_rdy(),
	.ram_we(ram_we), .ram_addr(ram_addr), .ram_din(ram_din), .ram_be(ram_be), .ram_wbusy(ram_wbusy),
	.sr_we(1'b0), .sr_addr(29'd0), .sr_din(64'd0), .sr_be(8'd0),
	.DDRAM_CLK(), .DDRAM_BUSY(g_busy), .DDRAM_BURSTCNT(g_burstcnt), .DDRAM_ADDR(g_addr), .DDRAM_DOUT(g_dout),
	.DDRAM_DOUT_READY(g_dout_ready), .DDRAM_RD(g_rd), .DDRAM_DIN(g_din), .DDRAM_BE(g_be), .DDRAM_WE(g_we)
);
/* verilator lint_on PINCONNECTEMPTY */

ddr_arb #(.SAME_CLK(1'b1), .G_INFL(16)) ddr_arb
(
	.clk(CLK_SYS), .clk_sys(CLK_SYS),
	.sr_we(sr_we), .sr_addr(sr_addr), .sr_din(sr_din), .sr_be(sr_be),
	.g_rd(g_rd), .g_we(g_we), .g_addr(g_addr), .g_din(g_din), .g_be(g_be),
	.g_busy(g_busy), .g_dout(g_dout), .g_dout_ready(g_dout_ready),
	.a_rd(art_rd), .a_we(art_we), .a_burstcnt(art_burstcnt), .a_addr(art_addr), .a_din(art_din), .a_be(art_be),
	.a_busy(a_busy), .a_dout(a_dout), .a_dout_ready(a_dout_ready),
	.DDRAM_CLK(DDRAM_CLK), .DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD), .DDRAM_DIN(DDRAM_DIN),
	.DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE)
);

arcade_video #(256,24) arcade_video
(
	.*,

	.clk_video(CLK_SYS),

	.RGB_in(rgb_out),
	.HBlank(hblank),
	.VBlank(vblank),
	.HSync(hs),
	.VSync(vs),

	.fx(status[18:16])
);

taitoz80_dispatcher board
(
	.clk(CLK_SYS),
	.reset(reset),
	.pause(pause_cpu),
	.variant(game_var),
	.core_byte(core_byte),
	.game_flags2(game_flags2),
	.ce_pix(ce_pix),

	.in_ports(in_ports),
	.analog({gun_pos, tb2y, tb2x, tb1y, tb1x, bug_pedal, bug_wheel}),

	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wr0(ioctl_wr & (ioctl_index == 8'd0)),

	.rom_req(rom_req),
	.rom_addr(rom_addr),
	.rom_q(rom_q),
	.rom_rdy(rom_rdy),

	.ram_we(ram_we),
	.ram_addr(ram_addr),
	.ram_din(ram_din),
	.ram_be(ram_be),
	.ram_wbusy(ram_wbusy),

	.crt_flip(status[22]),
	.h_adj(status[40:37]),
	.v_adj(status[44:41]),

	.video_r(bd_r),
	.video_g(bd_g),
	.video_b(bd_b),
	.video_hs(bd_hs),
	.video_vs(bd_vs),
	.video_hblank(bd_hbl),
	.video_vblank(bd_vbl),

	.audio_l(audio_l),
	.audio_r(audio_r),

	.hs_address(hs_address),
	.hs_data_in(hs_data_in),
	.hs_data_out(hs_data_out),
	.hs_write(hs_write_enable)
);

hiscore #(
	.HS_ADDRESSWIDTH(16),
	.CFG_ADDRESSWIDTH(4),
	.CFG_LENGTHWIDTH(2)
) hi (
	.*,
	.clk(CLK_SYS),
	.paused(pause_cpu),
	.autosave(status[21]),
	.ram_address(hs_address),
	.data_from_ram(hs_data_out),
	.data_to_ram(hs_data_in),
	.data_from_hps(ioctl_dout),
	.data_to_hps(ioctl_din),
	.ram_write(hs_write_enable),
	.ram_intent_read(hs_access_read),
	.ram_intent_write(hs_access_write),
	.pause_cpu(hs_pause),
	.configured(hs_configured)
);

endmodule
