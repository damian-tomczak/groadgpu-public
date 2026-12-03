// Two-bank history ownership. Only a successful complete frame can become
// history. A completed output remains owned by its reader until release, even
// after its completion notification was consumed. All interfaces share clk.
// The caller must join/drain memory operations before asserting engine_done;
// this controller cannot cancel outstanding DDR/PCIe transactions on its own.
// Reset MUST also flush the engine and all memory/CDC queues. IDs are strictly
// increasing within a reset epoch; old responses from a different ID cannot
// complete a new job. A global reset is needed before reusing an ID namespace.
module taau_history_control (
    input wire clk, input wire rst,
    input wire frame_valid, output wire frame_ready,
    input wire [63:0] frame_id, previous_frame_id,
    input wire [13:0] input_width, input_height, output_width, output_height,
    input wire signed [31:0] jitter_x, jitter_y, previous_jitter_x, previous_jitter_y,
    input wire temporal, reset_history, depth_valid, motion_valid, static_scene,
    output reg job_valid, input wire job_ready,
    output reg [63:0] job_id,
    output reg job_history_valid,
    output reg job_read_bank, job_write_bank,
    input wire engine_done, output wire engine_done_ready,
    input wire [63:0] engine_done_id,
    input wire engine_error,
    output reg completion_valid, input wire completion_ready,
    output reg [1:0] completion_status,
    output reg [63:0] completion_id,
    input wire release_valid, output wire release_ready,
    input wire [63:0] release_id,
    output wire busy,
    output reg stale_done
);
    localparam [1:0] IDLE=0, SUBMIT=1, EXECUTE=2, COMPLETE=3;
    localparam [1:0] OK=0, INVALID_FRAME=1, ENGINE_FAILED=2;
    reg [1:0] state;
    reg have_history, history_bank, needs_release, released, have_id;
    reg [63:0] last_id;
    reg [63:0] history_id;
    reg [13:0] hw, hh, how, hoh;
    wire [13:0] pw, ph, pow, poh;
    reg signed [31:0] hjx,hjy;
    wire signed [31:0] pjx,pjy;
    wire pending_temporal;
    // Accepted private operands use two physical copies. Only the inactive
    // copy samples the live bus; long metadata/epoch qualification owns one
    // selector bit, never the 121 payload clock-enable sinks.
    (* syn_preserve=1 *) reg [120:0] pending_copy_a,pending_copy_b;
    (* syn_preserve=1 *) reg pending_select;
    wire [120:0] pending_payload=pending_select ? pending_copy_b : pending_copy_a;
    assign {pending_temporal,pw,ph,pow,poh,pjx,pjy}=pending_payload;
    always @(posedge clk)begin
        // Reset selects copy A below; clearing only that active copy preserves
        // the original private zeros without putting admission on payload CEs.
        if(rst)pending_copy_a<=0;
        else case(pending_select)
            1'b0: pending_copy_b<={temporal,input_width,input_height,output_width,output_height,jitter_x,jitter_y};
            1'b1: pending_copy_a<={temporal,input_width,input_height,output_width,output_height,jitter_x,jitter_y};
        endcase
    end
    wire [27:0] input_pixels = input_width * input_height;
    wire [27:0] output_pixels = output_width * output_height;
    wire dimensions_valid = input_width!=0 && input_height!=0 && output_width!=0 && output_height!=0
        && input_width<=8192 && input_height<=8192 && output_width<=8192 && output_height<=8192
        && input_pixels<=4194304 && output_pixels<=4194304;
    wire jitter_valid = jitter_x>=-65536 && jitter_x<=65536 && jitter_y>=-65536 && jitter_y<=65536
        && previous_jitter_x>=-65536 && previous_jitter_x<=65536
        && previous_jitter_y>=-65536 && previous_jitter_y<=65536;
    wire metadata_valid = dimensions_valid && jitter_valid && !(motion_valid && static_scene)
        && (!have_id || frame_id>last_id)
        && (!temporal || (depth_valid && (motion_valid || static_scene)));
    assign frame_ready = !rst && state==IDLE;
    // Drain obsolete notifications so they cannot block a completion FIFO.
    // Memory traffic itself must already have been quiesced by the engine.
    assign engine_done_ready = !rst;
    assign release_ready = !rst && state==COMPLETE && needs_release && !released && release_id==completion_id;
    assign busy = state!=IDLE;
    always @(posedge clk) begin
        if(rst) begin
            state<=IDLE; job_valid<=0; completion_valid<=0; have_history<=0;stale_done<=0;
            history_bank<=0; needs_release<=0; released<=0; have_id<=0;last_id<=0;
            job_history_valid<=0; job_read_bank<=0; job_write_bank<=1;
            job_id<=0; completion_id<=0; completion_status<=OK;
            history_id<=0; hw<=0;hh<=0;how<=0;hoh<=0;hjx<=0;hjy<=0;
            pending_select<=0;
        end else begin
            stale_done<=engine_done && engine_done_ready && (state!=EXECUTE || engine_done_id!=job_id);
            if(completion_valid && completion_ready) completion_valid<=0;
            if(release_valid && release_ready) released<=1;
            case(state)
                IDLE: if(frame_valid && frame_ready) begin
                    completion_id<=frame_id; job_id<=frame_id;
                    needs_release<=0; released<=0;
                    if(!metadata_valid) begin
                        have_history<=0; completion_valid<=1;
                        completion_status<=INVALID_FRAME; state<=COMPLETE;
                    end else begin
                        have_id<=1;last_id<=frame_id;
                        job_history_valid<=temporal && !reset_history && have_history
                            && previous_frame_id==history_id && history_id!=64'hffffffffffffffff
                            && frame_id==history_id+64'd1
                            && input_width==hw && input_height==hh && output_width==how && output_height==hoh
                            && previous_jitter_x==hjx && previous_jitter_y==hjy;
                        job_read_bank<=history_bank; job_write_bank<=!history_bank;
                        pending_select<=!pending_select;
                        job_valid<=1;state<=SUBMIT;
                    end
                end
                SUBMIT: if(job_valid && job_ready) begin job_valid<=0;state<=EXECUTE;end
                EXECUTE: if(engine_done && engine_done_ready && engine_done_id==job_id) begin
                    completion_valid<=1;completion_status<=engine_error ? ENGINE_FAILED : OK;
                    needs_release<=!engine_error;released<=0;
                    if(engine_error) have_history<=0;
                    else begin
                        have_history<=pending_temporal;history_id<=job_id;history_bank<=job_write_bank;
                        hw<=pw;hh<=ph;how<=pow;hoh<=poh;hjx<=pjx;hjy<=pjy;
                    end
                    state<=COMPLETE;
                end
                COMPLETE: if((!completion_valid || completion_ready)
                    && (!needs_release || released || (release_valid && release_ready))) state<=IDLE;
            endcase
        end
    end
endmodule
