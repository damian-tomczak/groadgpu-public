#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../gowin_gen2_startup.h"

static unsigned checks;
#define CHECK(x) do { ++checks; if (!(x)) { \
    fprintf(stderr, "line%d: %s\n", __LINE__, #x); exit(1); } } while (0)
struct fake {
    struct gowin_gen2_state initial;
    unsigned captures, writes, sleeps, polls;
    uint16_t write_word;
    uint64_t ms;
    int capture_error_at, write_error;
    bool pre_change, never_fast, one_unstable, frozen_clock, reverse_clock;
    bool root_error, ep_error, pending, BME, changed_target, link_disabled;
    bool no_dll, changed_cap, late_sample;
};
static struct fake fresh(void)
{
    struct fake f = {0};
    f.initial = (struct gowin_gen2_state){ .direct_root=true,
        .ep_cap=0x42, .root_cap=0x100042, .ep_flags=2, .root_flags=2,
        .ep_command=0x100, .ep_status=1, .root_status=0x10,
        .ep_link=0x1041, .root_link=0x3041, .ep_ctl=0x140,
        .root_ctl=0xc40, .root_ctl2=2 };
    f.ms = 100;
    return f;
}
static int capture(void *context, struct gowin_gen2_state *s)
{
    struct fake *f = context;
    ++f->captures;
    if (f->capture_error_at == (int)f->captures) return -ENODEV;
    *s = f->initial;
    if (!f->writes) {
        if (f->pre_change && f->captures == 2) s->root_ctl2 = 1;
        return 0;
    }
    ++f->polls;
    if (!f->never_fast) { s->ep_link=0x1042; s->root_link=0x3042; }
    if (f->one_unstable && f->polls == 3) s->ep_link=0x1012;
    if (f->root_error) s->root_status |= 1;
    if (f->ep_error) s->ep_status |= 8;
    if (f->pending) s->root_status |= 0x20;
    if (f->BME) s->ep_command |= 4;
    if (f->changed_target) s->root_ctl2 = 1;
    if (f->link_disabled) s->root_ctl |= 0x10;
    if (f->no_dll) s->root_link &= (uint16_t)~0x2000;
    if (f->changed_cap) s->ep_cap=0x12;
    if (f->late_sample && f->polls == 3) f->ms += 1200;
    return 0;
}
static int retrain(void *context, uint16_t old)
{
    struct fake *f = context;
    CHECK(old == f->initial.root_ctl);
    CHECK(f->writes == 0);
    ++f->writes; f->write_word = old | 0x20;
    return f->write_error;
}
static uint64_t now(void *context)
{
    struct fake *f = context;
    return f->reverse_clock && f->writes ? 0 : f->ms;
}
static void sleep_ms(void *context, unsigned ms)
{
    struct fake *f = context;
    CHECK(ms == 50); ++f->sleeps;
    if (!f->frozen_clock) f->ms += ms;
}
static int run(struct fake *f, bool enabled, bool probe,
               struct gowin_gen2_report *r)
{
    struct gowin_gen2_io io = { f, capture, retrain, now, sleep_ms };
    int rc = gowin_gen2_startup(enabled, probe, &io, r);
    CHECK(f->writes <= 1); CHECK(f->captures <= 23);
    return rc;
}
int main(void)
{
    struct fake f; struct gowin_gen2_report r;
    f=fresh(); CHECK(run(&f,true,false,&r)==0); CHECK(r.confirmed);
    CHECK(f.writes==1 && f.write_word==0xc60 && r.elapsed_ms==200);
    CHECK(r.stable_samples==5 && r.samples==5);
    f=fresh(); CHECK(run(&f,false,false,&r)==0); CHECK(f.captures==0 && !r.write_attempted);
    f=fresh(); CHECK(run(&f,true,true,&r)==0); CHECK(f.captures==0 && !r.write_attempted);
    f=fresh(); f.initial.direct_root=false; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes && r.action==G2_NOT_ROOT);
    for (unsigned speed=2; speed<=4; ++speed) {
        f=fresh(); f.initial.ep_link=(uint16_t)(0x1040|speed); f.initial.root_link=(uint16_t)(0x3040|speed);
        CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes && r.action==G2_ALREADY_FAST);
    }
    for (unsigned target=0; target<=4; ++target) if (target!=2) {
        f=fresh(); f.initial.root_ctl2=(uint16_t)target;
        CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes && r.action==G2_TARGET_POLICY);
    }
    f=fresh(); f.initial.root_flags=1; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.ep_flags=1; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.ep_cap=0x41; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.root_cap=0x41; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.ep_cap=0x12; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.ep_link=0x1011; CHECK(run(&f,true,false,&r)==0); CHECK(!f.writes);
    f=fresh(); f.initial.ep_command|=4; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.ep_status|=0x20; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.root_status|=0x20; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.ep_link|=0x800; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.root_link|=0x800; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.ep_ctl|=0x10; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.root_ctl|=0x10; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.initial.root_ctl|=0x20; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    f=fresh(); f.pre_change=true; CHECK(run(&f,true,false,&r)==-EBUSY); CHECK(!f.writes);
    for (int n=1;n<=3;++n) {
        f=fresh(); f.capture_error_at=n;
        CHECK(run(&f,true,false,&r)==-ENODEV); CHECK(f.writes==(unsigned)(n==3));
    }
    f=fresh(); f.write_error=-EIO; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1 && !r.confirmed);
    f=fresh(); f.root_error=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.ep_error=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.pending=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.BME=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.changed_target=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.changed_cap=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(f.writes==1);
    f=fresh(); f.late_sample=true; CHECK(run(&f,true,false,&r)==-ETIMEDOUT); CHECK(!r.confirmed);
    f=fresh(); f.reverse_clock=true; CHECK(run(&f,true,false,&r)==-EIO); CHECK(!r.confirmed);
    f=fresh(); f.never_fast=true; CHECK(run(&f,true,false,&r)==-ETIMEDOUT); CHECK(f.writes==1 && r.elapsed_ms==1000);
    f=fresh(); f.link_disabled=true; CHECK(run(&f,true,false,&r)==-ETIMEDOUT); CHECK(f.writes==1);
    f=fresh(); f.no_dll=true; CHECK(run(&f,true,false,&r)==-ETIMEDOUT); CHECK(f.writes==1);
    f=fresh(); f.no_dll=true; f.initial.root_cap &= ~0x100000U;
    CHECK(run(&f,true,false,&r)==0); CHECK(r.confirmed);
    f=fresh(); f.frozen_clock=true; CHECK(run(&f,true,false,&r)==-ETIMEDOUT); CHECK(f.writes==1 && f.sleeps==20);
    f=fresh(); f.one_unstable=true; CHECK(run(&f,true,false,&r)==0); CHECK(r.confirmed && r.elapsed_ms==250);
    /* Previously-set errors are retained, never cleared. Repeated events
     * behind those sticky bits are not observable from this policy. */
    f=fresh(); f.initial.root_status|=1; CHECK(run(&f,true,false,&r)==0); CHECK(r.after.root_status==0x11);
    puts("gen2 startup checks PASS"); printf("checks=%u\n",checks); return 0;
}
