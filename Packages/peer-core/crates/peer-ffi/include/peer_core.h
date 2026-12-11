/*
 * peer-core: one device on the local network, for apps not written in Rust.
 *
 * Everything crosses as UTF-8 JSON. Strings this library returns are freed with
 * peer_string_free; strings the app returns from `inbound` are freed with the app's own
 * `free_string`. Callbacks run on the library's threads, never the caller's; after
 * peer_node_close returns, none is running and none will run again.
 * The requests and events are listed in crates/peer-ffi/src/lib.rs.
 */
#ifndef PEER_CORE_H
#define PEER_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PeerNode PeerNode;

typedef struct {
    void *context;
    /* Something happened: {"event": "peers", ...}, {"event": "settled", ...}, ... */
    void (*event)(void *context, const char *json);
    /* A message coming in, {"phase": "check" | "keep", "from": {...}, "envelope": {...}}.
     * Returns NULL to take it, or a refusal {"code": "...", "error": "..."}. */
    char *(*inbound)(void *context, const char *json);
    void (*free_string)(void *context, char *string);
} PeerCallbacks;

/* Opens the device kept in the configuration's folders. NULL on failure, with the reason
 * in *error when error is not NULL. */
PeerNode *peer_node_open(const char *config_json, PeerCallbacks callbacks, char **error);

/* One request, {"op": "...", ...}. Answers {"ok": ...} or {"error": {...}}. Blocks while
 * it sends, so call it off the main thread. */
char *peer_node_call(PeerNode *node, const char *request_json);

/* Stops the device and waits until no callback runs. The node is freed. */
void peer_node_close(PeerNode *node);

void peer_string_free(char *string);

#ifdef __cplusplus
}
#endif

#endif
