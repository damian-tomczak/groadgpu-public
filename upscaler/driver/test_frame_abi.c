/* SPDX-License-Identifier: GPL-2.0 */
#include <stddef.h>
#include "../include/taau_transport.h"
#include "../include/taau_frame_transport.h"
#define A(x) _Static_assert(x,#x)
A(sizeof(struct taau_transport_xfer)==32);
A(TAAU_TRANSPORT_XFER==0xc0205401u);
A(sizeof(struct taau_frame_bank)==12);
A(sizeof(struct taau_frame_config)==80);
A(offsetof(struct taau_frame_config,banks)==8);
A(sizeof(struct taau_frame_descriptor)==88);
A(offsetof(struct taau_frame_descriptor,frame_id)==8);
A(offsetof(struct taau_frame_descriptor,previous_frame_id)==16);
A(offsetof(struct taau_frame_descriptor,input_width)==24);
A(offsetof(struct taau_frame_descriptor,jitter_x)==40);
A(offsetof(struct taau_frame_descriptor,history_weight)==56);
A(offsetof(struct taau_frame_descriptor,color_base)==64);
A(offsetof(struct taau_frame_descriptor,reactive_stride)==84);
A(sizeof(struct taau_frame_exec)==120);
A(offsetof(struct taau_frame_exec,frame)==8);
A(offsetof(struct taau_frame_exec,sequence)==96);
A(offsetof(struct taau_frame_exec,bank_flags)==116);
A(sizeof(struct taau_frame_release)==16);
A(offsetof(struct taau_frame_release,frame_id)==8);
A(TAAU_FRAME_CONFIG==0x40505410u);
A(TAAU_FRAME_EXEC==0xc0785411u);
A(TAAU_FRAME_RELEASE==0x40105412u);
int main(void){return 0;}
