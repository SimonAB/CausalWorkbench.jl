# SPDX-License-Identifier: MIT

using Test
using CausalWorkbench

const _EXPECTED_FINDER = Bool[
    1 1 1 1 1 1 1
    1 0 0 0 0 0 1
    1 0 1 1 1 0 1
    1 0 1 1 1 0 1
    1 0 1 1 1 0 1
    1 0 0 0 0 0 1
    1 1 1 1 1 1 1
]

function _decode_qr_roundtrip(mat::Matrix{Bool})
    n = size(mat, 1)
    v = (n - 17) ÷ 4
    spec = CausalWorkbench._QR_V1_TO_V10_L[v]

    # Decode and verify both 15-bit format info copies.
    fmt1 = 0
    for i in 0:14
        bit = if i < 6
            mat[i + 1, 9]
        elseif i < 8
            mat[i + 2, 9]
        elseif i == 8
            mat[9, 8]
        else
            mat[9, 15 - i]
        end
        bit && (fmt1 |= (1 << i))
    end
    fmt2 = 0
    for i in 0:14
        bit = i < 8 ? mat[9, n - i] : mat[n - 15 + i + 1, 9]
        bit && (fmt2 |= (1 << i))
    end
    @test fmt1 == fmt2

    unmasked_fmt = fmt1 ⊻ 0x5412
    ec_level = (unmasked_fmt >> 13) & 0b11
    mask_id = (unmasked_fmt >> 10) & 0b111
    @test ec_level == 0b01 # Level L
    @test fmt1 == CausalWorkbench._qr_format_bits(mask_id)

    # Reconstruct fixed mask to extract data + EC bits in zig-zag order.
    fixed = falses(n, n)
    dummy = falses(n, n)
    CausalWorkbench._qr_place_finder!(dummy, fixed, 0, 0)
    CausalWorkbench._qr_place_finder!(dummy, fixed, 0, n - 7)
    CausalWorkbench._qr_place_finder!(dummy, fixed, n - 7, 0)
    CausalWorkbench._qr_place_alignment!(dummy, fixed, spec.align)
    CausalWorkbench._qr_place_timing!(dummy, fixed)
    fixed[4 * v + 10, 9] = true
    CausalWorkbench._qr_reserve_format!(fixed)
    CausalWorkbench._qr_place_version!(dummy, fixed, v)

    bits = Bool[]
    col = n - 1
    up = true
    while col >= 0
        col == 6 && (col -= 1)
        rows = up ? ((n - 1):-1:0) : (0:(n - 1))
        for r in rows, dc in 0:1
            c = col - dc
            if !fixed[r + 1, c + 1]
                bit = mat[r + 1, c + 1] ⊻ CausalWorkbench._qr_mask_cond(mask_id, r, c)
                push!(bits, bit)
            end
        end
        col -= 2
        up = !up
    end

    total_cw = spec.total_cw
    @test length(bits) == total_cw * 8 + spec.rem_bits
    all_cw = Vector{UInt8}(undef, total_cw)
    for i in 1:total_cw
        val = UInt8(0)
        base = (i - 1) * 8
        for k in 1:8
            val = (val << 1) | UInt8(bits[base + k])
        end
        all_cw[i] = val
    end

    # De-interleave data and EC blocks and verify Reed-Solomon syndromes are zero.
    num_blocks = spec.g1_blocks + spec.g2_blocks
    block_lens = vcat(fill(spec.g1_data_cw, spec.g1_blocks), fill(spec.g2_data_cw, spec.g2_blocks))
    data_blocks = [UInt8[] for _ in 1:num_blocks]
    ec_blocks = [UInt8[] for _ in 1:num_blocks]

    pos = 1
    max_data_len = maximum(block_lens)
    for col_idx in 1:max_data_len
        for b in 1:num_blocks
            if col_idx <= block_lens[b]
                push!(data_blocks[b], all_cw[pos])
                pos += 1
            end
        end
    end
    for _ in 1:spec.ec_per_block
        for b in 1:num_blocks
            push!(ec_blocks[b], all_cw[pos])
            pos += 1
        end
    end
    @test pos == total_cw + 1

    for b in 1:num_blocks
        @test CausalWorkbench._qr_rs_remainder(data_blocks[b], spec.ec_per_block) == ec_blocks[b]
    end

    data_stream = reduce(vcat, data_blocks)
    data_bits = Bool[]
    for byte in data_stream, k in 7:-1:0
        push!(data_bits, ((byte >> k) & 1) != 0)
    end
    mode = 0
    for k in 1:4
        mode = (mode << 1) | Int(data_bits[k])
    end
    @test mode == 0b0100 # Byte mode
    len_bits = v <= 9 ? 8 : 16
    nbytes = 0
    for k in 5:(4 + len_bits)
        nbytes = (nbytes << 1) | Int(data_bits[k])
    end
    out_bytes = Vector{UInt8}(undef, nbytes)
    offset = 4 + len_bits
    for i in 1:nbytes
        val = UInt8(0)
        for k in 1:8
            val = (val << 1) | UInt8(data_bits[offset + (i - 1) * 8 + k])
        end
        out_bytes[i] = val
    end
    return String(out_bytes)
end

@testset "Terminal QR Encoder & Renderer" begin
    @testset "Version sizing, finder patterns, dark module, and version info" begin
        # Version 1: 21x21
        m1 = qr_matrix("hello")
        @test size(m1) == (21, 21)
        @test m1[1:7, 1:7] == _EXPECTED_FINDER
        @test m1[1:7, 15:21] == _EXPECTED_FINDER
        @test m1[15:21, 1:7] == _EXPECTED_FINDER
        @test m1[4 * 1 + 10, 9] == true # dark module at 0-indexed (4v+9, 8)
        @test _decode_qr_roundtrip(m1) == "hello"

        # Empty string -> Version 1
        m_empty = qr_matrix("")
        @test size(m_empty) == (21, 21)
        @test _decode_qr_roundtrip(m_empty) == ""

        # Typical Tailscale URL (51 bytes) -> Version 3 (29x29)
        ts_url = "https://host.tail12345.ts.net/?token=abcdef1234567890"
        m_ts = qr_matrix(ts_url)
        @test size(m_ts) == (29, 29)
        @test m_ts[1:7, 1:7] == _EXPECTED_FINDER
        @test m_ts[1:7, 23:29] == _EXPECTED_FINDER
        @test m_ts[23:29, 1:7] == _EXPECTED_FINDER
        @test m_ts[4 * 3 + 10, 9] == true
        @test _decode_qr_roundtrip(m_ts) == ts_url

        # Version 7+ (140 bytes -> V7 45x45, 271 bytes -> V10 57x57)
        for (v, payload) in ((7, "x"^140), (10, "y"^271))
            mv = qr_matrix(payload)
            n = 21 + 4 * (v - 1)
            @test size(mv) == (n, n)
            @test mv[1:7, 1:7] == _EXPECTED_FINDER
            @test mv[1:7, (n - 6):n] == _EXPECTED_FINDER
            @test mv[(n - 6):n, 1:7] == _EXPECTED_FINDER
            @test mv[4 * v + 10, 9] == true

            # Verify 18-bit BCH version info placement in both regions.
            ver_bits = CausalWorkbench._qr_version_bits(v)
            for idx in 0:17
                expected = ((ver_bits >> idx) & 1) != 0
                a = idx ÷ 3 + 1
                b = n - 11 + (idx % 3) + 1
                @test mv[a, b] == expected
                @test mv[b, a] == expected
            end
            @test _decode_qr_roundtrip(mv) == payload
        end

        # Boundary tests across all Versions 1..10 + UTF-8 multi-byte payload.
        for len in (17, 18, 32, 33, 53, 54, 78, 79, 106, 107, 134, 135, 154, 155, 192, 193, 230, 231, 271)
            s = "a"^len
            @test _decode_qr_roundtrip(qr_matrix(s)) == s
        end
        utf8_msg = "https://host.ts.net/?n=" * "é"^20
        @test _decode_qr_roundtrip(qr_matrix(utf8_msg)) == utf8_msg

        @test_throws ArgumentError qr_matrix("z"^272)
    end

    @testset "terminal_qr and print_terminal_qr rendering" begin
        url = "https://host.tail12345.ts.net/?token=abcdef1234567890"
        n = size(qr_matrix(url), 1)
        rendered = terminal_qr(url)
        @test !isempty(rendered)
        lines = split(rendered, '\n')
        @test length(lines) == cld(n + 4, 2)
        @test all(line -> length(line) == n + 4, lines)
        @test any(ch -> ch in ('█', '▀', '▄', ' '), rendered)
        @test all(ch -> ch in ('█', '▀', '▄', ' ', '\n'), rendered)

        # invert=true swaps foreground and background half-blocks cleanly.
        inverted = terminal_qr(url; invert = true)
        swap = Dict('█' => ' ', ' ' => '█', '▀' => '▄', '▄' => '▀', '\n' => '\n')
        @test String([swap[c] for c in rendered]) == inverted

        # Custom border sizes.
        r0 = terminal_qr("hi"; border = 0)
        lines0 = split(r0, '\n')
        @test length(lines0) == cld(21, 2)
        @test all(line -> length(line) == 21, lines0)
        @test_throws ArgumentError terminal_qr("hi"; border = -1)

        # print_terminal_qr writes exact output + trailing newline.
        io = IOBuffer()
        print_terminal_qr(io, url; border = 2, invert = false)
        @test String(take!(io)) == rendered * "\n"
    end

    @testset "qr_svg SVG rendering" begin
        url = "https://host.tail12345.ts.net/?token=abcdef1234567890"
        mat = qr_matrix(url)
        n = size(mat, 1)
        total = n + 8
        px = total * 6
        svg = qr_svg(url)

        @test startswith(svg, "<svg ")
        @test endswith(svg, "</svg>")
        @test occursin("xmlns=\"http://www.w3.org/2000/svg\"", svg)
        @test occursin("viewBox=\"0 0 $total $total\"", svg)
        @test occursin("width=\"$px\"", svg)
        @test occursin("height=\"$px\"", svg)
        @test occursin("shape-rendering=\"crispEdges\"", svg)
        @test occursin("role=\"img\"", svg)
        @test occursin("aria-label=\"QR code\"", svg)
        @test occursin("<rect width=\"$total\" height=\"$total\" fill=\"#ffffff\"/>", svg)
        @test occursin("<path d=\"", svg)
        @test occursin("\" fill=\"#0f172a\"/>", svg)
        @test length(collect(eachmatch(r"M\d+ \d+h1v1h-1z", svg))) == count(mat)

        svg_custom = qr_svg("hi"; border = 2, module_px = 4)
        @test occursin("viewBox=\"0 0 25 25\"", svg_custom)
        @test occursin("width=\"100\"", svg_custom)
        @test occursin("height=\"100\"", svg_custom)
        @test occursin("<rect width=\"25\" height=\"25\" fill=\"#ffffff\"/>", svg_custom)

        @test_throws ArgumentError qr_svg("hi"; border = -1)
        @test_throws ArgumentError qr_svg("hi"; module_px = 0)
    end

    @testset "share_workbench and causal_workbench qr keyword contracts" begin
        @test_throws ArgumentError share_workbench(; mode = :local, qr = :invalid)
        @test hasmethod(share_workbench, Tuple{}; )
        @test hasmethod(causal_workbench, Tuple{})
        @test hasmethod(causal_workbench, Tuple{String})
    end
end
