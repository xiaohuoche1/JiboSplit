#ifndef JBS_SESSION_H
#define JBS_SESSION_H

#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

typedef enum {
    JBSSessionIdle = 0,
    JBSSessionStarting,
    JBSSessionActive,
    JBSSessionStopping
} JBSSessionState;

typedef struct {
    JBSSessionState state;
    uint64_t generation;
} JBSSession;

/* Zero initialization is equivalent. Initialize ONCE before exposing this
 * owner to callbacks: reinitializing a live owner would reuse old tokens.
 * All operations must run on one serialized queue (normally the main thread).
 * This is a logical guard, not an atomic lock or a process/session launcher.
 * The ObjC adapter owns app identity and compares app strings before starting.
 */
static inline void JBSSessionInit(JBSSession *session) {
    if (session != NULL) {
        session->state = JBSSessionIdle;
        session->generation = 0;
    }
}

/* Returns a new nonzero token, or zero without mutation if non-idle/null/
 * exhausted. Rejects all duplicate starts, even before activation completes.
 * Generation never wraps: after UINT64_MAX, create a genuinely new owner only
 * after all old callbacks are gone. Never recycle tokens in the same owner. */
static inline uint64_t JBSSessionBeginStart(JBSSession *session) {
    if (session == NULL || session->state != JBSSessionIdle ||
        session->generation == UINT64_MAX) return 0;
    ++session->generation;
    session->state = JBSSessionStarting;
    return session->generation;
}

/* Idle has no current operation, even though it retains its last generation. */
static inline bool JBSSessionIsCurrent(const JBSSession *session,
                                       uint64_t generation) {
    return session != NULL && generation != 0 &&
           session->generation == generation &&
           (session->state == JBSSessionStarting ||
            session->state == JBSSessionActive ||
            session->state == JBSSessionStopping);
}

/* Returns whether this completion was accepted, not whether startup succeeded.
 * Failure returns to Idle; callers must dispose partial native resources before
 * completing failure. A late success after cancellation is ignored. */
static inline bool JBSSessionCompleteStart(JBSSession *session,
                                          uint64_t generation, bool success) {
    if (!JBSSessionIsCurrent(session, generation) ||
        session->state != JBSSessionStarting) return false;
    session->state = success ? JBSSessionActive : JBSSessionIdle;
    return true;
}

/* Supports cancellation while Starting. Repeated stop requests are rejected;
 * adapters may treat false as an idempotent no-op, never duplicate teardown. */
static inline bool JBSSessionBeginStop(JBSSession *session,
                                      uint64_t generation) {
    if (!JBSSessionIsCurrent(session, generation) ||
        (session->state != JBSSessionStarting &&
         session->state != JBSSessionActive)) return false;
    session->state = JBSSessionStopping;
    return true;
}

/* Keep Stopping until native cleanup is complete; only then admit a new start. */
static inline bool JBSSessionCompleteStop(JBSSession *session,
                                         uint64_t generation) {
    if (!JBSSessionIsCurrent(session, generation) ||
        session->state != JBSSessionStopping) return false;
    session->state = JBSSessionIdle;
    return true;
}

#endif /* JBS_SESSION_H */
