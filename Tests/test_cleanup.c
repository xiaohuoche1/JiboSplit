#include "../Sources/JBS.h"
#include <assert.h>
#include <stdio.h>
static unsigned checks;
#define CHECK(x) do {assert(x); ++checks;} while(0)
int main(void) {
    /* Model an early refusal with no dispatch: no restoration obligation. */
    JBSCleanupState refused={0};
    CHECK(JBSCleanupCanStart(&refused));
    CHECK(JBSCleanupFinishAttempt(&refused,true,false));
    CHECK(!refused.changedForeground && JBSCleanupCanStart(&refused));
    /* Model a dispatch that throws: ownership MUST survive failed restore. */
    JBSCleanupState attempted={0};
    JBSCleanupBeginForegroundSend(&attempted);
    CHECK(attempted.changedForeground && !JBSCleanupCanStart(&attempted));
    CHECK(!JBSCleanupFinishAttempt(&attempted,true,false));
    CHECK(attempted.failed && attempted.changedForeground);
    CHECK(!JBSCleanupCanStart(&attempted));
    CHECK(JBSCleanupFinishAttempt(&attempted,true,true));
    CHECK(JBSCleanupCanStart(&attempted));
    for (unsigned initial=0; initial<4; ++initial)
    for (unsigned first=0; first<4; ++first)
    for (unsigned retry=0; retry<4; ++retry) {
        JBSCleanupState s={initial&1,initial&2,false};
        bool host=s.enabledHost && !(first&1), fg=s.changedForeground && !(first&2);
        bool ok=JBSCleanupFinishAttempt(&s,first&1,first&2);
        CHECK(s.enabledHost==host); CHECK(s.changedForeground==fg);
        CHECK(ok==(!host&&!fg)); CHECK(JBSCleanupCanStart(&s)==ok);
        host=host&&!(retry&1); fg=fg&&!(retry&2);
        ok=JBSCleanupFinishAttempt(&s,retry&1,retry&2);
        CHECK(s.enabledHost==host); CHECK(s.changedForeground==fg);
        CHECK(ok==(!host&&!fg)); CHECK(JBSCleanupCanStart(&s)==ok);
        CHECK(JBSCleanupFinishAttempt(&s,true,true));
        CHECK(JBSCleanupCanStart(&s));
    }
    for (unsigned active=0; active<2; ++active)
    for (unsigned successes=0; successes<4; ++successes) {
        JBSSession session; JBSSessionInit(&session);
        uint64_t token=JBSSessionBeginStart(&session);
        if(active) CHECK(JBSSessionCompleteStart(&session,token,true));
        CHECK(JBSSessionBeginStop(&session,token));
        bool complete=JBSCleanupFinishSession(&session,token,successes&1,successes&2);
        CHECK(complete==(successes==3));
        if(!complete) {
            CHECK(session.state==JBSSessionStopping);
            CHECK(!JBSSessionBeginStart(&session));
            CHECK(!JBSSessionBeginStop(&session,token));
            CHECK(JBSCleanupFinishSession(&session,token,true,true));
        }
        CHECK(session.state==JBSSessionIdle);
        CHECK(JBSCleanupFinishSession(&session,token,true,true));
        CHECK(JBSSessionBeginStart(&session)>token);
    }
    puts("PASS cleanup ownership/retry/session assertions");
    printf("checks=%u; portable state only, NOT native scene recovery validation\n",checks);
}
