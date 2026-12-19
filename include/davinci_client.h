/*
 * daVinci client C ABI.
 *
 * This is the contract the Swift app builds against. Handles are opaque,
 * every extensible struct begins with `size` (set it to `sizeof(type)`),
 * and every allocation has an explicit free function. The client calls the
 * single wake callback when new state is ready to read; it never calls back
 * into the client from inside the callback.
 *
 * Threading: a client may be used from several threads. Calls that mutate a
 * view are serialized by the client. A frame returned by acquire_frame is an
 * immutable copy and stays valid until release_frame.
 */
#ifndef DAVINCI_CLIENT_H
#define DAVINCI_CLIENT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DAVINCI_CLIENT_ABI_VERSION 1u

typedef struct davinci_client davinci_client;
typedef struct davinci_frame davinci_frame;

typedef enum davinci_status {
    DAVINCI_OK = 0,
    DAVINCI_INVALID_ARGUMENT = 1,
    DAVINCI_OUT_OF_MEMORY = 2,
    DAVINCI_NOT_CONNECTED = 3,
    DAVINCI_NOT_FOUND = 4,
    DAVINCI_UNAVAILABLE = 5,
    DAVINCI_LIMIT_EXCEEDED = 6,
    DAVINCI_PROTOCOL_ERROR = 7,
    DAVINCI_IO_ERROR = 8
} davinci_status;

/* One wake per client. The callback may run on the client's I/O thread. */
typedef void (*davinci_wake_callback)(void *context);

const char *davinci_client_version(void);
uint32_t davinci_client_abi_version(void);

davinci_client *davinci_client_new(davinci_wake_callback wake, void *context);
void davinci_client_free(davinci_client *client);

/* Connection and control. One client drives one machine connection; call
 * connect once. The client owns an I/O thread and invokes the wake callback
 * when the drawable mirror changes. */
davinci_status davinci_client_connect(davinci_client *client, const char *socket_path);

/* Latest sanitized remote SSH stderr diagnostic for this client. The text is
 * bounded, stripped of ASCII control characters, untrusted, and meant only
 * for display (never logging). Pass NULL for buffer to query kind and length
 * in *out_info. When no diagnostic is recorded, out_info->kind is
 * DAVINCI_REMOTE_DIAGNOSTIC_NONE, out_info->text_len is 0, and DAVINCI_OK is
 * returned. */
typedef enum davinci_remote_diagnostic_kind {
    DAVINCI_REMOTE_DIAGNOSTIC_NONE = 0,
    DAVINCI_REMOTE_DIAGNOSTIC_STDERR = 1,
    DAVINCI_REMOTE_DIAGNOSTIC_HOST_KEY_CHANGED = 2,
    DAVINCI_REMOTE_DIAGNOSTIC_HOST_KEY_UNKNOWN = 3,
    DAVINCI_REMOTE_DIAGNOSTIC_AUTHENTICATION_FAILED = 4
} davinci_remote_diagnostic_kind;

typedef struct davinci_remote_diagnostic {
    size_t size;
    uint32_t kind;
    uint32_t reserved;
    size_t text_len;
} davinci_remote_diagnostic;

davinci_status davinci_client_remote_diagnostic(davinci_client *client,
                                                davinci_remote_diagnostic *out_info,
                                                uint8_t *buffer,
                                                size_t capacity);

davinci_status davinci_client_request(davinci_client *client,
                                      uint64_t request_id,
                                      const char *method,
                                      const uint8_t *json,
                                      size_t json_len);

typedef struct davinci_view_size {
    size_t size;
    uint16_t cols;
    uint16_t rows;
    uint16_t cell_width;
    uint16_t cell_height;
} davinci_view_size;

/* `out_stream_id` is a client-local view handle, not the daemon's stream ID.
 * It is stable until detach and is what the pane calls use below. */
davinci_status davinci_client_attach(davinci_client *client,
                                     const uint8_t pane_id[16],
                                     const davinci_view_size *size,
                                     uint64_t *out_stream_id);
davinci_status davinci_client_detach(davinci_client *client, uint64_t stream_id);
davinci_status davinci_client_set_view_size(davinci_client *client,
                                            uint64_t stream_id,
                                            const davinci_view_size *size);

/* Input. The daemon encodes keys, mouse and paste against authoritative modes. */
typedef struct davinci_key {
    size_t size;
    uint8_t action;
    uint8_t flags;
    uint16_t mods;
    uint16_t consumed_mods;
    uint8_t _reserved[2];
    uint32_t key;
    uint32_t unshifted;
    const uint8_t *text;
    size_t text_len;
} davinci_key;

typedef struct davinci_mouse {
    size_t size;
    uint8_t action;
    uint8_t button;
    uint16_t mods;
    float x;
    float y;
} davinci_mouse;

davinci_status davinci_client_send_key(davinci_client *client,
                                       uint64_t stream_id,
                                       const davinci_key *key);
davinci_status davinci_client_send_mouse(davinci_client *client,
                                         uint64_t stream_id,
                                         const davinci_mouse *mouse);
davinci_status davinci_client_send_paste(davinci_client *client,
                                         uint64_t stream_id,
                                         uint32_t paste_id,
                                         uint8_t last,
                                         const uint8_t *bytes,
                                         size_t len);
davinci_status davinci_client_send_text(davinci_client *client,
                                        uint64_t stream_id,
                                        const uint8_t *bytes,
                                        size_t len);

/*
 * Frames. The fixed cell layout is part of the ABI:
 *   { u32 text, u32 fg, u32 bg, u16 style, u8 width, u8 flags }
 * Colors are 0x00RRGGBB, 0xFF000000 | palette index, or DAVINCI_COLOR_DEFAULT.
 */
#define DAVINCI_COLOR_DEFAULT 0xFFFFFFFFu
#define DAVINCI_COLOR_PALETTE 0x80000000u

typedef struct davinci_cell {
    uint32_t text;
    uint32_t fg;
    uint32_t bg;
    uint16_t style;
    uint8_t width;
    uint8_t flags;
} davinci_cell;

typedef enum davinci_cell_flags {
    DAVINCI_CELL_WIDE = 1u << 0,
    DAVINCI_CELL_WIDE_TAIL = 1u << 1,
    DAVINCI_CELL_SELECTED = 1u << 2,
    DAVINCI_CELL_HYPERLINK = 1u << 3,
    DAVINCI_CELL_PROMPT = 1u << 4,
    DAVINCI_CELL_INPUT = 1u << 5
} davinci_cell_flags;

/* Style bits match the engine's 16-bit flags: attributes in bits 0-7 and
 * the underline style in bits 8-10. */
typedef enum davinci_style_flags {
    DAVINCI_STYLE_BOLD = 1u << 0,
    DAVINCI_STYLE_ITALIC = 1u << 1,
    DAVINCI_STYLE_FAINT = 1u << 2,
    DAVINCI_STYLE_BLINK = 1u << 3,
    DAVINCI_STYLE_INVERSE = 1u << 4,
    DAVINCI_STYLE_INVISIBLE = 1u << 5,
    DAVINCI_STYLE_STRIKETHROUGH = 1u << 6,
    DAVINCI_STYLE_OVERLINE = 1u << 7
} davinci_style_flags;

typedef struct davinci_row_id {
    uint64_t bits[2];
} davinci_row_id;

typedef struct davinci_grapheme {
    size_t size;
    uint32_t cell;   /* row-major cell index */
    uint32_t offset; /* into davinci_frame.codepoints */
    uint32_t length; /* codepoints including the base */
} davinci_grapheme;

typedef struct davinci_image {
    size_t size;
    uint32_t id;
    int32_t row;
    int32_t col;
    uint32_t width;
    uint32_t height;
    uint32_t layer;
    int32_t z;
    uint32_t data_offset;
    uint32_t data_length;
} davinci_image;

struct davinci_frame {
    size_t size;
    uint32_t abi_version;
    uint32_t cols;
    uint32_t rows;
    uint32_t cursor_col;
    uint32_t cursor_row;
    uint32_t cursor_style; /* 0 bar, 1 block, 2 underline, 3 hollow block */
    uint32_t cursor_visible;
    uint32_t cursor_blinking;
    uint32_t default_fg;
    uint32_t default_bg;
    uint32_t cursor_color;
    uint32_t cursor_color_default;
    uint32_t dirty_row_count;
    uint32_t row_count;
    uint64_t sequence;
    const davinci_row_id *row_ids;  /* row_count entries */
    const uint32_t *dirty_rows;     /* row indices into row_ids/cells */
    const davinci_cell *cells;      /* row_count * cols, row-major */
    uint32_t grapheme_count;
    const davinci_grapheme *graphemes;
    uint32_t codepoint_count;
    const uint32_t *codepoints;
    uint32_t image_count;
    const davinci_image *images;
    size_t image_bytes;
    const uint8_t *image_data;
};

davinci_status davinci_client_acquire_frame(davinci_client *client,
                                            uint64_t stream_id,
                                            const davinci_frame **out_frame);
void davinci_client_release_frame(davinci_client *client, davinci_frame *frame);

/* Selection. Coordinates are zero-based and inclusive. */
typedef enum davinci_selection_kind {
    DAVINCI_SELECTION_NONE = 0,
    DAVINCI_SELECTION_CHARACTER = 1,
    DAVINCI_SELECTION_WORD = 2,
    DAVINCI_SELECTION_LINE = 3,
    DAVINCI_SELECTION_BLOCK = 4
} davinci_selection_kind;

typedef struct davinci_selection {
    size_t size;
    int32_t start_col;
    int32_t start_row;
    int32_t end_col;
    int32_t end_row;
    uint32_t kind;
} davinci_selection;

davinci_status davinci_client_set_selection(davinci_client *client,
                                            uint64_t stream_id,
                                            const davinci_selection *selection);
/* Pass NULL buffer to query the byte length in *out_len. */
davinci_status davinci_client_selection_text(davinci_client *client,
                                             uint64_t stream_id,
                                             uint8_t *buffer,
                                             size_t capacity,
                                             size_t *out_len);

/* Explicit hyperlinks. Returns the OSC 8 URI at a viewport cell (zero-based)
 * or a zero length when the cell has none. Pass NULL buffer to query the byte
 * length in *out_len. Callers must not substitute the displayed text: only
 * this URI is the true target. */
davinci_status davinci_client_hyperlink_uri(davinci_client *client,
                                            uint64_t stream_id,
                                            uint16_t column,
                                            uint32_t row,
                                            uint8_t *buffer,
                                            size_t capacity,
                                            size_t *out_len);

/* Program title. Copies the latest title the view's mirror applied from
 * OSC 0 or 2, in the same order as the pane's output, so every change is
 * readable on the next wake without a control request. The copy is bounded
 * to 1 KiB of UTF-8, cut at a character boundary. A zero length means no
 * title is set since the mirror was built (attach, resync or full reset).
 * Reading is a pure state copy: the mirror installs no callback and never
 * replies. The bytes are untrusted program text, to display and never log.
 * Whether a title belongs to the foreground program is still `pane.info`'s
 * answer. Pass NULL buffer to query the byte length in *out_len. */
davinci_status davinci_client_title(davinci_client *client,
                                    uint64_t stream_id,
                                    uint8_t *buffer,
                                    size_t capacity,
                                    size_t *out_len);

/* Search. Results are byte offsets into the view's plain text. */
typedef enum davinci_search_flags {
    DAVINCI_SEARCH_CASE_SENSITIVE = 1u << 0,
    DAVINCI_SEARCH_BACKWARD = 1u << 1
} davinci_search_flags;

typedef struct davinci_search_result {
    size_t size;
    uint32_t matches;
    uint32_t first_offset;
    uint32_t selected_offset;
} davinci_search_result;

davinci_status davinci_client_search(davinci_client *client,
                                     uint64_t stream_id,
                                     const uint8_t *needle,
                                     size_t needle_len,
                                     uint32_t flags,
                                     davinci_search_result *out_result);

typedef enum davinci_scroll_kind {
    DAVINCI_SCROLL_UP = 0,
    DAVINCI_SCROLL_DOWN = 1,
    DAVINCI_SCROLL_TOP = 2,
    DAVINCI_SCROLL_BOTTOM = 3,
    DAVINCI_SCROLL_ABSOLUTE = 4
} davinci_scroll_kind;

davinci_status davinci_client_scroll(davinci_client *client,
                                     uint64_t stream_id,
                                     uint32_t kind,
                                     int32_t value);

#ifdef __cplusplus
}
#endif

#endif /* DAVINCI_CLIENT_H */
