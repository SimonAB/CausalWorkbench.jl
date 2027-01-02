# SPDX-License-Identifier: MIT

# Zero-dependency ISO/IEC 18004 QR Code encoder (Byte mode, Error Correction
# Level L, Versions 1..10 supporting up to 271 UTF-8 bytes) and Unicode
# half-block terminal renderer for sharing Causal Workbench URLs.

const _QRVersionSpec = @NamedTuple{
    version::Int,
    total_cw::Int,
    ec_per_block::Int,
    g1_blocks::Int,
    g1_data_cw::Int,
    g2_blocks::Int,
    g2_data_cw::Int,
    rem_bits::Int,
    align::Vector{Int},
}

const _QR_V1_TO_V10_L = (
    _QRVersionSpec((1, 26, 7, 1, 19, 0, 0, 0, Int[])),
    _QRVersionSpec((2, 44, 10, 1, 34, 0, 0, 7, [6, 18])),
    _QRVersionSpec((3, 70, 15, 1, 55, 0, 0, 7, [6, 22])),
    _QRVersionSpec((4, 100, 20, 1, 80, 0, 0, 7, [6, 26])),
    _QRVersionSpec((5, 134, 26, 1, 108, 0, 0, 7, [6, 30])),
    _QRVersionSpec((6, 172, 18, 2, 68, 0, 0, 7, [6, 34])),
    _QRVersionSpec((7, 196, 20, 2, 78, 0, 0, 0, [6, 22, 38])),
    _QRVersionSpec((8, 242, 24, 2, 97, 0, 0, 0, [6, 24, 42])),
    _QRVersionSpec((9, 292, 30, 2, 116, 0, 0, 0, [6, 26, 46])),
    _QRVersionSpec((10, 346, 18, 2, 68, 2, 69, 0, [6, 28, 50])),
)

function _build_gf256_tables()
    exp_tbl = Vector{UInt8}(undef, 255)
    log_tbl = zeros(UInt8, 256)
    x = 1
    for i in 0:254
        exp_tbl[i + 1] = UInt8(x)
        log_tbl[x + 1] = UInt8(i)
        x <<= 1
        if x >= 256
            x ⊻= 0x11d
        end
    end
    return exp_tbl, log_tbl
end

const _QR_GF_EXP, _QR_GF_LOG = _build_gf256_tables()

@inline function _qr_gf_mul(a::UInt8, b::UInt8)::UInt8
    (a == 0x00 || b == 0x00) && return 0x00
    idx = (Int(_QR_GF_LOG[Int(a) + 1]) + Int(_QR_GF_LOG[Int(b) + 1])) % 255
    return _QR_GF_EXP[idx + 1]
end

function _qr_rs_generator(nec::Int)
    g = UInt8[0x01]
    for i in 0:(nec - 1)
        root = _QR_GF_EXP[i + 1]
        g_next = zeros(UInt8, length(g) + 1)
        for j in eachindex(g)
            g_next[j] ⊻= g[j]
            g_next[j + 1] ⊻= _qr_gf_mul(g[j], root)
        end
        g = g_next
    end
    return g
end

function _qr_rs_remainder(data::Vector{UInt8}, nec::Int)
    gen = _qr_rs_generator(nec)
    rem = Vector{UInt8}(undef, length(data) + nec)
    copyto!(rem, 1, data, 1, length(data))
    fill!(@view(rem[(length(data) + 1):end]), 0x00)
    for i in eachindex(data)
        coef = rem[i]
        coef == 0x00 && continue
        for j in 2:length(gen)
            rem[i + j - 1] ⊻= _qr_gf_mul(gen[j], coef)
        end
    end
    return rem[(length(data) + 1):end]
end

@inline function _qr_total_data_cw(spec::_QRVersionSpec)
    return spec.g1_blocks * spec.g1_data_cw + spec.g2_blocks * spec.g2_data_cw
end

@inline function _qr_char_count_bits(version::Int)
    return version <= 9 ? 8 : 16
end

function _qr_max_bytes(spec::_QRVersionSpec)
    cap_bits = _qr_total_data_cw(spec) * 8
    header_bits = 4 + _qr_char_count_bits(spec.version)
    return (cap_bits - header_bits) ÷ 8
end

function _qr_select_version(nbytes::Int)
    for spec in _QR_V1_TO_V10_L
        nbytes <= _qr_max_bytes(spec) && return spec
    end
    max_cap = _qr_max_bytes(_QR_V1_TO_V10_L[end])
    throw(ArgumentError(
        "QR input exceeds Version 10 Level L Byte-mode capacity ($max_cap UTF-8 bytes, got $nbytes bytes).",
    ))
end

@inline function _push_bits!(bits::Vector{Bool}, val::Integer, nbits::Int)
    for k in (nbits - 1):-1:0
        push!(bits, ((val >> k) & 1) != 0)
    end
    return bits
end

function _qr_encode_data_bits(bytes::Vector{UInt8}, spec::_QRVersionSpec)
    total_data_cw = _qr_total_data_cw(spec)
    cap_bits = total_data_cw * 8
    bits = Bool[]
    sizehint!(bits, cap_bits)

    # Byte mode indicator (0100) + character count indicator + payload bytes.
    _push_bits!(bits, 0b0100, 4)
    _push_bits!(bits, length(bytes), _qr_char_count_bits(spec.version))
    for b in bytes
        _push_bits!(bits, b, 8)
    end

    # Terminator (up to 4 zero bits) and pad to byte boundary.
    term = min(4, cap_bits - length(bits))
    for _ in 1:term
        push!(bits, false)
    end
    while length(bits) % 8 != 0
        push!(bits, false)
    end

    # Pack into data codewords and pad with alternating 0xEC / 0x11.
    data_cw = Vector{UInt8}(undef, total_data_cw)
    ncw = length(bits) ÷ 8
    for i in 1:ncw
        val = UInt8(0)
        base = (i - 1) * 8
        for k in 1:8
            val = (val << 1) | UInt8(bits[base + k])
        end
        data_cw[i] = val
    end
    for i in (ncw + 1):total_data_cw
        data_cw[i] = isodd(i - ncw) ? 0xec : 0x11
    end
    return data_cw
end

function _qr_interleave_codewords(data_cw::Vector{UInt8}, spec::_QRVersionSpec)
    blocks = Vector{Vector{UInt8}}()
    ec_blocks = Vector{Vector{UInt8}}()
    offset = 1
    for _ in 1:spec.g1_blocks
        blk = data_cw[offset:(offset + spec.g1_data_cw - 1)]
        push!(blocks, blk)
        push!(ec_blocks, _qr_rs_remainder(blk, spec.ec_per_block))
        offset += spec.g1_data_cw
    end
    for _ in 1:spec.g2_blocks
        blk = data_cw[offset:(offset + spec.g2_data_cw - 1)]
        push!(blocks, blk)
        push!(ec_blocks, _qr_rs_remainder(blk, spec.ec_per_block))
        offset += spec.g2_data_cw
    end

    max_data_len = max(spec.g1_data_cw, spec.g2_data_cw)
    out_bits = Bool[]
    sizehint!(out_bits, spec.total_cw * 8 + spec.rem_bits)

    for col in 1:max_data_len
        for blk in blocks
            col <= length(blk) && _push_bits!(out_bits, blk[col], 8)
        end
    end
    for col in 1:spec.ec_per_block
        for ec in ec_blocks
            _push_bits!(out_bits, ec[col], 8)
        end
    end
    for _ in 1:spec.rem_bits
        push!(out_bits, false)
    end
    return out_bits
end

function _qr_place_finder!(mat::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool}, r0::Int, c0::Int)
    n = size(mat, 1)
    for dr in 0:6, dc in 0:6
        dark = (dr == 0 || dr == 6 || dc == 0 || dc == 6) ||
               (2 <= dr <= 4 && 2 <= dc <= 4)
        mat[r0 + dr + 1, c0 + dc + 1] = dark
        fixed[r0 + dr + 1, c0 + dc + 1] = true
    end
    # 1-module white separator border around the 7x7 finder.
    for d in -1:7
        for (r, c) in ((r0 - 1, c0 + d), (r0 + 7, c0 + d), (r0 + d, c0 - 1), (r0 + d, c0 + 7))
            if 0 <= r < n && 0 <= c < n
                mat[r + 1, c + 1] = false
                fixed[r + 1, c + 1] = true
            end
        end
    end
    return nothing
end

function _qr_place_alignment!(mat::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool}, coords::Vector{Int})
    isempty(coords) && return nothing
    for cr in coords, cc in coords
        overlaps = false
        for dr in -2:2, dc in -2:2
            if fixed[cr + dr + 1, cc + dc + 1]
                overlaps = true
                break
            end
        end
        overlaps && continue
        for dr in -2:2, dc in -2:2
            mat[cr + dr + 1, cc + dc + 1] = max(abs(dr), abs(dc)) != 1
            fixed[cr + dr + 1, cc + dc + 1] = true
        end
    end
    return nothing
end

function _qr_place_timing!(mat::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool})
    n = size(mat, 1)
    for i in 8:(n - 9)
        dark = iseven(i)
        if !fixed[7, i + 1]
            mat[7, i + 1] = dark
            fixed[7, i + 1] = true
        end
        if !fixed[i + 1, 7]
            mat[i + 1, 7] = dark
            fixed[i + 1, 7] = true
        end
    end
    return nothing
end

function _qr_reserve_format!(fixed::AbstractMatrix{Bool})
    n = size(fixed, 1)
    for i in 0:8
        i != 6 && (fixed[9, i + 1] = true)
        i != 6 && (fixed[i + 1, 9] = true)
    end
    for i in 0:7
        fixed[9, n - 7 + i] = true
        i < 7 && (fixed[n - 6 + i, 9] = true)
    end
    return nothing
end

function _qr_version_bits(version::Int)::Int
    d = version << 12
    for shift in 5:-1:0
        if ((d >> (shift + 12)) & 1) != 0
            d ⊻= (0x1f25 << shift)
        end
    end
    return (version << 12) | d
end

function _qr_place_version!(mat::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool}, version::Int)
    version < 7 && return nothing
    n = size(mat, 1)
    bits = _qr_version_bits(version)
    for idx in 0:17
        dark = ((bits >> idx) & 1) != 0
        a = idx ÷ 3
        b = n - 11 + (idx % 3)
        mat[a + 1, b + 1] = dark
        fixed[a + 1, b + 1] = true
        mat[b + 1, a + 1] = dark
        fixed[b + 1, a + 1] = true
    end
    return nothing
end

function _qr_format_bits(mask_id::Int)::Int
    # Error correction level L indicator is 01 (binary).
    data = (0b01 << 3) | mask_id
    d = data << 10
    for shift in 4:-1:0
        if ((d >> (shift + 10)) & 1) != 0
            d ⊻= (0x537 << shift)
        end
    end
    return ((data << 10) | d) ⊻ 0x5412
end

function _qr_write_format!(mat::AbstractMatrix{Bool}, mask_id::Int)
    n = size(mat, 1)
    fmt = _qr_format_bits(mask_id)
    for i in 0:14
        dark = ((fmt >> i) & 1) != 0
        # Copy 1: around top-left finder (bits 0..14 from (0,8) to (8,0)).
        if i < 6
            mat[i + 1, 9] = dark
        elseif i < 8
            mat[i + 2, 9] = dark
        elseif i == 8
            mat[9, 8] = dark
        else
            mat[9, 15 - i] = dark
        end
        # Copy 2: bottom-left column (bits 14..8) and top-right row (bits 7..0).
        if i < 8
            mat[9, n - i] = dark
        else
            mat[n - 15 + i + 1, 9] = dark
        end
    end
    return nothing
end

function _qr_place_data_bits!(mat::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool}, bits::Vector{Bool})
    n = size(mat, 1)
    bit_idx = 1
    col = n - 1
    up = true
    while col >= 0
        col == 6 && (col -= 1)
        rows = up ? ((n - 1):-1:0) : (0:(n - 1))
        for r in rows
            for dc in 0:1
                c = col - dc
                if !fixed[r + 1, c + 1]
                    mat[r + 1, c + 1] = bit_idx <= length(bits) ? bits[bit_idx] : false
                    bit_idx += 1
                end
            end
        end
        col -= 2
        up = !up
    end
    bit_idx == length(bits) + 1 ||
        error("Internal QR layout mismatch: placed $(bit_idx - 1) bits, expected $(length(bits)).")
    return nothing
end

@inline function _qr_mask_cond(mask_id::Int, r::Int, c::Int)::Bool
    if mask_id == 0
        return (r + c) % 2 == 0
    elseif mask_id == 1
        return r % 2 == 0
    elseif mask_id == 2
        return c % 3 == 0
    elseif mask_id == 3
        return (r + c) % 3 == 0
    elseif mask_id == 4
        return ((r ÷ 2) + (c ÷ 3)) % 2 == 0
    elseif mask_id == 5
        return ((r * c) % 2) + ((r * c) % 3) == 0
    elseif mask_id == 6
        return (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    else
        return (((r + c) % 2) + ((r * c) % 3)) % 2 == 0
    end
end

function _qr_apply_mask!(dst::AbstractMatrix{Bool}, base::AbstractMatrix{Bool}, fixed::AbstractMatrix{Bool}, mask_id::Int)
    n = size(base, 1)
    copyto!(dst, base)
    for c in 0:(n - 1), r in 0:(n - 1)
        if !fixed[r + 1, c + 1] && _qr_mask_cond(mask_id, r, c)
            dst[r + 1, c + 1] = !dst[r + 1, c + 1]
        end
    end
    _qr_write_format!(dst, mask_id)
    return dst
end

function _qr_line_penalty(mat::AbstractMatrix{Bool}, row_major::Bool)::Int
    n = size(mat, 1)
    pen = 0
    for i in 1:n
        run_len = 0
        prev = false
        for j in 1:n
            cur = row_major ? mat[i, j] : mat[j, i]
            if j == 1 || cur != prev
                if run_len >= 5
                    pen += 3 + (run_len - 5)
                end
                run_len = 1
                prev = cur
            else
                run_len += 1
            end
        end
        if run_len >= 5
            pen += 3 + (run_len - 5)
        end

        # N3: 1:1:3:1:1 dark/light ratio preceded or followed by 4 light modules.
        for j in 1:(n - 10)
            a = row_major ? mat[i, j] : mat[j, i]
            b = row_major ? mat[i, j + 1] : mat[j + 1, i]
            c = row_major ? mat[i, j + 2] : mat[j + 2, i]
            d = row_major ? mat[i, j + 3] : mat[j + 3, i]
            e = row_major ? mat[i, j + 4] : mat[j + 4, i]
            f = row_major ? mat[i, j + 5] : mat[j + 5, i]
            g = row_major ? mat[i, j + 6] : mat[j + 6, i]
            h = row_major ? mat[i, j + 7] : mat[j + 7, i]
            k = row_major ? mat[i, j + 8] : mat[j + 8, i]
            l = row_major ? mat[i, j + 9] : mat[j + 9, i]
            m = row_major ? mat[i, j + 10] : mat[j + 10, i]
            if (a && !b && c && d && e && !f && g && !h && !k && !l && !m) ||
               (!a && !b && !c && !d && e && !f && g && h && k && !l && m)
                pen += 40
            end
        end
    end
    return pen
end

function _qr_penalty(mat::AbstractMatrix{Bool})::Int
    n = size(mat, 1)
    pen = _qr_line_penalty(mat, true) + _qr_line_penalty(mat, false)

    # N2: 2x2 blocks of identical color.
    for r in 1:(n - 1), c in 1:(n - 1)
        v = mat[r, c]
        if mat[r + 1, c] == v && mat[r, c + 1] == v && mat[r + 1, c + 1] == v
            pen += 3
        end
    end

    # N4: deviation from 50% dark modules.
    dark = count(mat)
    total = n * n
    pct = (100 * dark) / total
    prev5 = floor(Int, pct / 5) * 5
    next5 = ceil(Int, pct / 5) * 5
    pen += 10 * min(abs(prev5 - 50) ÷ 5, abs(next5 - 50) ÷ 5)
    return pen
end

"""
    qr_matrix(text::AbstractString) -> Matrix{Bool}

Encode `text` as an ISO/IEC 18004 QR Code (Byte mode, Error Correction Level L,
Versions 1 through 10 supporting up to 271 UTF-8 bytes) and return a square
`Matrix{Bool}` where `true` denotes a dark module and `false` denotes a light
module.
"""
function qr_matrix(text::AbstractString)::Matrix{Bool}
    bytes = Vector{UInt8}(codeunits(String(text)))
    spec = _qr_select_version(length(bytes))
    data_cw = _qr_encode_data_bits(bytes, spec)
    bits = _qr_interleave_codewords(data_cw, spec)

    n = 17 + 4 * spec.version
    base = fill(false, n, n)
    fixed = fill(false, n, n)

    _qr_place_finder!(base, fixed, 0, 0)
    _qr_place_finder!(base, fixed, 0, n - 7)
    _qr_place_finder!(base, fixed, n - 7, 0)
    _qr_place_alignment!(base, fixed, spec.align)
    _qr_place_timing!(base, fixed)

    # ISO/IEC 18004 dark module at 0-indexed (4*v + 9, 8) => 1-indexed (4*v + 10, 9).
    base[4 * spec.version + 10, 9] = true
    fixed[4 * spec.version + 10, 9] = true

    _qr_reserve_format!(fixed)
    _qr_place_version!(base, fixed, spec.version)
    _qr_place_data_bits!(base, fixed, bits)

    best_mat = Matrix{Bool}(undef, n, n)
    cand = Matrix{Bool}(undef, n, n)
    best_pen = typemax(Int)
    for mask_id in 0:7
        _qr_apply_mask!(cand, base, fixed, mask_id)
        pen = _qr_penalty(cand)
        if pen < best_pen
            best_pen = pen
            copyto!(best_mat, cand)
        end
    end
    return best_mat
end

function _render_terminal_qr(mat::AbstractMatrix{Bool}; border::Int = 2, invert::Bool = false)::String
    border >= 0 || throw(ArgumentError("border must be non-negative, got $border."))
    n = size(mat, 1)
    size(mat, 2) == n || throw(ArgumentError("QR matrix must be square, got $(size(mat))."))
    total = n + 2 * border
    lines = Vector{String}(undef, cld(total, 2))
    buf = IOBuffer()

    @inbounds for r in 1:2:total
        truncate(buf, 0)
        for c in 1:total
            mr1 = r - border
            mr2 = (r + 1) - border
            mc = c - border
            top_dark = (1 <= mr1 <= n && 1 <= mc <= n) ? mat[mr1, mc] : false
            bot_dark = (1 <= mr2 <= n && 1 <= mc <= n) ? mat[mr2, mc] : false
            top_fg = invert ? top_dark : !top_dark
            bot_fg = invert ? bot_dark : !bot_dark
            ch = if top_fg && bot_fg
                '█'
            elseif top_fg
                '▀'
            elseif bot_fg
                '▄'
            else
                ' '
            end
            write(buf, ch)
        end
        lines[(r + 1) ÷ 2] = String(take!(buf))
    end
    return join(lines, '\n')
end

"""
    terminal_qr(text::AbstractString; border::Int = 2, invert::Bool = false) -> String

Render `qr_matrix(text)` as a multi-line Unicode half-block string (`'█'`, `'▀'`,
`'▄'`, `' '`) with a `border`-module quiet zone, packing two vertical modules per
terminal line for a square aspect ratio.

By default (`invert = false`), light modules and the quiet zone are drawn with
bright foreground blocks (`'█'`) and dark modules with spaces (`' '`), which
scans reliably on dark terminal themes. Pass `invert = true` on light terminal
themes so dark modules are drawn with `'█'` and the quiet zone with `' '`.
"""
function terminal_qr(text::AbstractString; border::Int = 2, invert::Bool = false)::String
    return _render_terminal_qr(qr_matrix(text); border = border, invert = invert)
end

"""
    print_terminal_qr(io::IO, text::AbstractString; border::Int = 2, invert::Bool = false)
    print_terminal_qr(text::AbstractString; border::Int = 2, invert::Bool = false)

Print `terminal_qr(text; border, invert)` to `io` (defaulting to `stdout`).
"""
function print_terminal_qr(io::IO, text::AbstractString; border::Int = 2, invert::Bool = false)
    println(io, terminal_qr(text; border = border, invert = invert))
    return nothing
end

print_terminal_qr(text::AbstractString; kwargs...) = print_terminal_qr(stdout, text; kwargs...)

"""
    qr_svg(text::AbstractString; border::Int = 4, module_px::Int = 6) -> String

Render `qr_matrix(text)` as a standalone SVG string with a `border`-module
white quiet zone (`#ffffff`) and crisp `#0f172a` dark modules scaled to
`module_px` pixels per module.
"""
function qr_svg(text::AbstractString; border::Int = 4, module_px::Int = 6)::String
    border >= 0 || throw(ArgumentError("border must be non-negative, got $border."))
    module_px >= 1 || throw(ArgumentError("module_px must be at least 1, got $module_px."))
    mat = qr_matrix(text)
    n = size(mat, 1)
    total = n + 2 * border
    px = total * module_px
    buf = IOBuffer()
    print(
        buf,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 ", total, ' ', total,
        "\" width=\"", px, "\" height=\"", px,
        "\" shape-rendering=\"crispEdges\" role=\"img\" aria-label=\"QR code\">",
        "<rect width=\"", total, "\" height=\"", total, "\" fill=\"#ffffff\"/>",
        "<path d=\"",
    )
    @inbounds for r in 1:n, c in 1:n
        if mat[r, c]
            print(buf, 'M', (c - 1) + border, ' ', (r - 1) + border, "h1v1h-1z")
        end
    end
    print(buf, "\" fill=\"#0f172a\"/></svg>")
    return String(take!(buf))
end
