/*
 * fw2v_hw.h - register-level model of the ENGINE slot of the P10 image for the independent FW2
 * suite.  The model is written from Spec v2.4 Appendix D.3/D.4/D.11 and from the RTL files
 * eits_p10_csr.v, eits_p10_preprocess.v, eits_p10_cam_ring_writer.v and eits_p10_traffic.v - it
 * shares nothing with the lane's tests/mock_p10_top.c.
 *
 * The firmware under test is built with -DHOST_TEST: every MMIO access ends in eits_mock_rd32 /
 * eits_mock_wr32 (bsp/ae350_soc.h), which this model implements.  Time is the 32-bit mcycle
 * counter: every register access costs hw_access_cycles CPU cycles, eits_mock_wait_until jumps
 * to the deadline, and all blocks run on that clock (engine node time, camera frames, ...).
 */
#ifndef FW2V_HW_H
#define FW2V_HW_H

#include <stdint.h>

/* ------------------------------------------------------------------------------------ clock ---- */
extern uint64_t hw_now;                 /* CPU cycles (800 MHz) */
extern uint32_t hw_access_cycles;       /* cost of one MMIO access */
void hw_set_now(uint64_t t);
void hw_seed(uint64_t s);
void hw_advance(uint64_t cycles);       /* time passes without an access */

/* ------------------------------------------------------------------------- access bookkeeping -- */
typedef struct {
    uint64_t t;
    uint32_t off;      /* offset inside the ENGINE slot */
    uint32_t val;      /* written value, or the value read */
    uint8_t wr;
} HwAcc;
#define HW_LOG_MAX 20000u
extern HwAcc hw_log[HW_LOG_MAX];
extern unsigned hw_log_n;
extern unsigned long long hw_n_rd, hw_n_wr;
extern unsigned hw_bad_slot;            /* accesses outside the ENGINE slot */
extern unsigned hw_bad_align;           /* unaligned MMIO accesses */
extern unsigned hw_unknown_off;         /* ENGINE offsets that no block decodes (read 0, write ignored) */
void hw_log_clear(void);
/* ring buffer of the last accesses (always on), for failure analysis */
#define HW_TRACE_N 256u
extern HwAcc hw_trace[HW_TRACE_N];
extern unsigned long hw_trace_n;
void hw_trace_dump(unsigned last);

/* ----------------------------------------------------------------------------------- ENGINE ---- */
enum { ENG_IDLE = 0, ENG_RUN = 1, ENG_DONE = 2, ENG_FAULT = 3 };

typedef struct {
    /* architectural registers (Spec D.3) */
    uint32_t ctrl_enable, ctrl_irq_en;
    uint32_t job_desc, wrow_base, wparam_base;
    uint32_t irq_status;
    uint32_t job_done_id, job_done_cycles, fault_info;
    uint32_t prog_base, param_base, prog_count, param_count, watchdog, irq_mask, st_cfg;
    uint32_t epoch;
    int state;
    uint32_t job_id;
    uint8_t cur;
    uint64_t t_job0, t_node_end;
    uint32_t chain_cnt;
    uint32_t done[3];                   /* scoreboard done bits 0..83 */
    uint32_t busy_bits[3];
    uint32_t fault_bits[3];
    /* descriptor / parameter store (HOST window) */
    uint8_t desc[84][16], param[84][16];
    uint8_t desc_written[84], param_written[84];
    uint32_t host_idx, host_is_param, host_auto_inc, host_phase;
    uint32_t host_w[3];
    uint32_t host_error, host_written_count, host_irq_en;
    unsigned host_rows_written;         /* model statistic: committed rows */
    /* what the job sequencer would see: latched at an accepted JOB_SUBMIT */
    uint32_t lat_job_desc, lat_wrow, lat_wparam, lat_id;
    unsigned submits_accepted, submits_ignored_code0, submits_ignored_disabled, submits_ignored_fault,
             submits_busy_fault;
    unsigned resets;
    uint32_t last_node_started;
    /* test options (all default to the plain RTL behaviour) */
    uint32_t node_cycles;               /* CPU cycles one node takes */
    int fault_node;                     /* -1, else the node at which an engine fault is raised */
    uint8_t fault_cause;
    int hang_node;                      /* -1, else the node at which the job stalls for ever */
    int reset_stuck;                    /* SOFT_RESET does not bring the engine back */
    int wrong_done_id;                  /* JOB_DONE_ID reads code ^ 0x100 */
    int drop_done_node;                 /* -1, else the done bit of this node is not set at COMMIT */
    int rb_flip_off;                    /* -1, else a read of this offset returns value ^ rb_flip_mask */
    uint32_t rb_flip_mask;
    unsigned swallow_submits;           /* the next N valid submits vanish (engine never starts) */
    int host_fail_after;                /* -1, else HOST_STAT.error is raised when this many rows have been committed */
} HwEngine;

extern HwEngine hw_eng;
void hw_eng_reset(void);                                            /* power-on state, options default */
void hw_eng_load_tables(const uint8_t *desc84x16, const uint8_t *param84x16);   /* back door */
int hw_eng_crc8_ok(const uint8_t row[16]);
uint8_t hw_eng_crc8(const uint8_t row[16]);
unsigned hw_eng_done_count(void);
int hw_eng_node_done(unsigned n);

/* ----------------------------------------------------------------------------------- PRE ------ */
typedef struct {
    uint32_t ctrl, src, dst, shape, crop_xy, crop_wh, scale;
    uint32_t homo[8];
    uint32_t busy, done, error, src_fault, dst_fault, cfg_error;
    uint32_t model_latched, phase;
    uint64_t t_end;
    int running;
    /* latched at an accepted START */
    struct {
        uint32_t model, src, dst_base, w, h, crop_x, crop_y, crop_w, crop_h, sx, sy;
        uint32_t homo[8];
        unsigned valid;
    } lat;
    unsigned starts_accepted, starts_ignored_busy, cfg_errors, writes_while_busy;
    unsigned ctrl_writes_with_start;
    /* options */
    uint32_t run_cycles;                /* CPU cycles a valid job takes */
    int fault_mode;                     /* 0 none, 1 SRC_FAULT, 2 DST_FAULT, 3 ERROR without a cause bit */
    int hang;                           /* never finishes */
    int rb_flip_idx;                    /* -1, else register at this byte offset reads value ^ 1 */
} HwPre;
extern HwPre hw_pre;
void hw_pre_reset(void);

/* ---------------------------------------------------------------------- camera raw ring ------- */
#define HW_CAM_REC 256u
typedef struct {
    uint32_t seq, base, lin_start, off;
    uint8_t straddles;                  /* the frame crosses the end of the ring (wrap_policy 0) */
    uint64_t t_start, t_eof, t_drained;
    uint8_t valid, eof_done, drained;
} HwFrameRec;

typedef struct {
    /* options */
    uint32_t ring_bytes, frame_bytes;
    uint32_t period, period_jitter;     /* CPU cycles between VS edges (0 = camera stopped) */
    uint32_t active_cycles;             /* VS -> last beat accepted by the FIFO */
    uint32_t drain_cycles;              /* last beat accepted -> last beat in DDR (FIFO empty) */
    uint32_t ack_latency;               /* CAMR_ACK write -> effect on the read pointer */
    int wrap_policy;                    /* 0 as-built writer, 1 wrap fixed (gap counted), 2 gap released by the writer */
    /* RTL state */
    uint32_t reg_ring_base;
    uint32_t r_wr, r_rd;
    uint32_t frame_base, frame_seq, done_seq;
    int active, frame_eof, overflow, fifo_empty;
    uint64_t t_next_vs;
    /* statistics / oracle */
    uint32_t reserved, dropped, acks_applied, acks_ignored;
    uint32_t held_valid, held_seq;      /* set by the test while it holds a frame for the preprocess */
    unsigned viol_held_released;        /* an ACK released the bytes of the held frame */
    unsigned viol_ack_over_used;        /* an ACK larger than the bytes in use (the RTL ignores it) */
    unsigned viol_ack_zero;
    uint32_t newest_seen_by_base_read;  /* frame_seq that was current at the last FRAME_BASE read */
    uint8_t observed[HW_CAM_REC];       /* by seq & 255: FRAME_BASE was read while this frame was current */
    HwFrameRec rec[HW_CAM_REC];
    struct { uint32_t lin_start, len; } gap[8];
    unsigned gaps;
    struct { uint64_t t; uint32_t len; } ackq[32];
    unsigned ack_n;
} HwCam;
extern HwCam hw_cam;
void hw_cam_reset(void);
const HwFrameRec *hw_cam_frame(uint32_t seq);       /* NULL when the record has been recycled */
unsigned hw_cam_used(void);

/* --------------------------------------------------------------------------- traffic block ----- */
typedef struct {
    uint32_t ctrl_enable;
    uint32_t demand, green_ms, yellow_ms, allred_ms;
    uint32_t status_raw;                /* what TRAF_STATUS reads (set by the test) */
    unsigned fault_clear_pulses;
    unsigned ctrl_writes, demand_writes, green_writes, yellow_writes, allred_writes;
    uint32_t last_ctrl_write;
} HwTraf;
extern HwTraf hw_traf;
void hw_traf_reset(void);

/* everything to power-on */
void hw_reset_all(void);

#endif /* FW2V_HW_H */
