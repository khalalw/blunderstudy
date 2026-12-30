#pragma once
#include <stdint.h>
#include <stddef.h>

// Values only. The caller owns all buffers. Squares run from a1=0 to h8=63.
// An invalid board has fullmove=0. Legal moves use ordinary king destinations.
typedef struct {
    uint8_t pieces[64];
    uint32_t halfmove, fullmove;
    uint8_t black, rights, ep, check;
} STBoard;
typedef struct { uint8_t from, to, promotion; } STMove;
typedef struct { STBoard board; STMove move; uint8_t san[16]; } STStep;
STBoard st_load(const char *fen, size_t length);
size_t st_fen(STBoard board, uint8_t *out, size_t capacity);
// Four EPD fields, with a target square only for a legal en passant capture.
size_t st_practice_key(STBoard board, uint8_t *out, size_t capacity);
STBoard st_pass(STBoard board);
int32_t st_moves(STBoard board, STMove *out, size_t capacity);
STStep st_play(STBoard board, STMove move);
// First mate in legal move order, or board.fullmove == 0.
STStep st_first_mate(STBoard board);
// A zero only allows any attack. A zero attack means no proof. Poll synchronously.
typedef struct { STMove attack, defense, finish; } STMateLine;
STMateLine st_mate_in_two(STBoard board, STMove only, uint8_t (*cancelled)(void));
int32_t st_attacked(STBoard board, uint8_t square, uint8_t black);
// Geometric origins, including pinned pieces, even for an empty square.
// 0 for invalid input. The color flag is 0 for White and 1 for Black.
uint64_t st_attackers_to(STBoard board, uint8_t square, uint8_t black);
// Slider pinning the piece to its king, or 64 if absent or invalid.
// The pinned piece can still have legal moves along the pin line.
uint8_t st_pinner(STBoard board, uint8_t square);
// Space-separated normalized main line. Positive count on success, negative
// first invalid ply on a parse error, zero for an invalid call.
int32_t st_replay(STBoard board, const char *text, size_t length, uint8_t uci,
                  STStep *out, size_t capacity);
// One complete row per legal UCI ply. Returns 0 on invalid input or short
// output. Change is relative to the root mover, gain to the capturing side
// (INT16_MIN when absent or unknown). Target is 64 for a noncapture.
// Settled: 0 unknown, 1 no immediate material reply, 2 still open or terminal.
typedef struct {
    STStep step;
    int16_t change, gain;
    uint8_t target, recapture, settled;
} STPlyFact;
size_t st_explain(STBoard board, const char *text, size_t length, STPlyFact *out, size_t capacity);
typedef struct { uint8_t key[26], length; STMove move; } STHit;
STHit st_key(STBoard board);
// Validate normalized PGN tokens as in st_replay and return the final board.
// Supply exactly two bytes per ply (reference v1). Discard output if fullmove=0.
STBoard st_pack_mainline(STBoard start, const char *text, size_t length, uint8_t *out, size_t capacity);
int32_t st_reference(STBoard start, const uint8_t *data, size_t length, int8_t result, STStep *out, size_t capacity);
int32_t st_index(STBoard start, const uint8_t *data, size_t length, int8_t result, STHit *out, size_t capacity);
// 64 permitted-state masks, bits 0...12 for empty, PNBRQK, pnbrqk.
// Turn: 0 either, 1 white, 2 black. Isolated d-pawn: 0 off, 1 white, 2 black, 3 either.
// Returns first matching ply + 1, -1 for no match, or 0 for an invalid query or game.
int32_t st_pattern(STBoard start, const uint8_t *data, size_t length, int8_t result,
                   const uint16_t *allowed, size_t count, uint8_t turn, uint8_t isolated);
// Previous destination is 64 when absent. -1 invalid, 0 no offer, 1 offer.
int32_t st_offers_material(STBoard board, STMove move, uint8_t previous);
uint64_t st_targets(STBoard current, STBoard previous);
// Supply a legal history. Only the current board and possible repetitions are validated.
// -1 invalid, 0 ongoing, 2 draw, 3 mate, 5 automatic draw, 6 possible claim.
int32_t st_status(const STBoard *history, size_t count);
uint8_t st_dead_material(STBoard current);
// Side-specific possible mate on timeout. -1 invalid, 0 impossible, 1 possible.
int32_t st_possible_mate(STBoard current, uint8_t black);
uint8_t st_sacrifice(STBoard current, const STMove *line, size_t count);
// Occupied target only. 0 incomplete or unsupported, 1 proved, 2 disproved.
uint8_t st_exchange_at_least(STBoard current, STMove capture, uint8_t minimum);
// One legal capture for the side to move. Target is the victim's square,
// or 64 for invalid input or a noncapture. Recapturers can legally take
// on capture.to. Gain is signed for the mover, INT16_MIN when unknown.
typedef struct { uint64_t recapturers; int16_t gain; uint8_t target; } STCaptureFact;
STCaptureFact st_capture_fact(STBoard board, STMove capture);
// Same exchange codes. Only test the quiet branch if the pass proved recovery.
// Both searches poll cancelled synchronously before each exchange.
typedef struct { uint8_t passed, quiet; } STRecovery;
STRecovery st_recovery(STBoard board, STMove quiet, STMove capture, uint8_t tolerance, uint8_t (*cancelled)(void));
// Input order. 0 no recovery, 1 recapturable, 2 otherwise, 3 no proved attack.
typedef struct { STMove move; uint8_t risk; } STQuiet;
uint8_t st_quiet_risks(STBoard board, STQuiet *rows, size_t count, const STMove *attacks,
                       size_t length, uint8_t minimum, uint8_t (*cancelled)(void));
// First supported jump in legal order, or jump.board.fullmove == 0.
// Exclusions are destinations from this knight. A defense prevents the
// jump, moves one target out of reach, or allows the given capture.
typedef struct { STStep jump, capture; uint8_t first, second, escaped; } STFork;
STFork st_knight_fork(STBoard after, uint8_t from, STMove reply, uint64_t excluded,
                      uint8_t minimum, uint8_t (*cancelled)(void));
// Positive captures, then mates in legal order (gain 0, target king, SAN).
// A mating capture can have both rows.
// Leave previous.fullmove zero when there is no preceding board.
typedef struct { STMove move; uint8_t target, gain, isNew, san[16]; } STThreat;
typedef struct { uint16_t count; uint8_t hypothetical, complete; } STThreatScan;
STThreatScan st_threats(STBoard current, STBoard previous, STThreat *out, size_t capacity);
typedef struct {
    uint64_t attackers, defenders, pinned;
    // For each supporting piece, the friendly square in front of it. 64 if absent.
    uint8_t front[64];
} STInspection;
STInspection st_inspect(STBoard current, uint8_t square);
uint32_t st_motifs(STBoard current, const STMove *line, size_t count, uint8_t lastCapture);
// One row per legal reply. Outcome belongs to the next side to move.
typedef struct { STMove mv; uint8_t principal; int32_t outcome; } STOption;
int32_t st_choices(const char *path, size_t length, const STBoard *history, size_t count,
                   int32_t *before, STOption *rows, size_t capacity);
// -1 unavailable files, 0 unknown, 1 win, 2 draw, 3 loss, 4 draw under the 50-move rule,
// 5 automatic draw, 6 draw by claim. Results are for the side to move.
int32_t st_probe(const char *path, size_t length, const STBoard *history, size_t count);
// Byte length of the embedded manifest. Copies it only if the buffer fits.
size_t st_table_catalog(uint8_t *out, size_t capacity);
// Borrow two distinct open files at their current offsets, writing at most
// limit bytes with a 128 MiB window. Poll cancelled synchronously on this thread.
// 1 complete, 2 incomplete frame at EOF, 0 error or cancellation.
int32_t st_zstd(int32_t input, int32_t output, uint64_t limit, uint8_t (*cancelled)(void));
// One PGN record. Null out queries capacity, otherwise returns bytes written.
// 0 on error. decompress = 0 to compress, 1 to restore.
size_t st_pgn_zstd(const uint8_t *input, size_t length, uint8_t *out, size_t capacity, uint8_t decompress);
