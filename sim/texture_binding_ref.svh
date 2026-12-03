// Immutable test textures. Storage follows the host's smallest-first mip
// layout, but expected sampling is computed from coordinates, not DUT taps.
function automatic [63:0] binding_base(input integer texture_id);
    binding_base = 64'h98000000 + texture_id * 64'h100000;
endfunction

function automatic [127:0] binding_descriptor(input integer texture_id,
                                              input bit linear_filter);
    reg [127:0] d;
    begin
        d = 0;
        d[63:0] = binding_base(texture_id);
        d[79:64] = 16;
        d[95:80] = 16;
        d[103:96] = 1;
        d[106:104] = linear_filter ? 1 : 0;
        d[107] = linear_filter;
        if (texture_id>=2) begin
            d[127]=1;
            d[126:112]=15'h1200+texture_id;
        end
        binding_descriptor = d;
    end
endfunction

function automatic [31:0] binding_texel(input integer texture_id, level, x, y);
    reg [7:0] r, g, b;
    begin
        r = (texture_id%2 ? 144 : 32) + 3*x;
        g = 16 + 5*y;
        b = (texture_id%2 ? 64 : 160) + (texture_id>=2 ? 24 : 0) + 7*level;
        binding_texel = {8'hff, r, g, b};
    end
endfunction

function automatic integer binding_resource(input reg [63:0] addr);
    begin
        binding_resource = -1;
        for (integer i=0; i<4; i=i+1)
            if (addr >= binding_base(i) && addr < binding_base(i)+(i>=2 ? 1392 : 1472))
                binding_resource = i;
    end
endfunction

function automatic [7:0] binding_index(input integer byte_offset);
    integer offset, dim, tile, in_tile, x, y;
    begin
        offset=byte_offset;
        binding_index=8'hxx;
        for (integer level=4; level>=0; level--) begin
            dim=16>>level;
            if (dim<4) dim=4;
            if (offset>=0 && offset<dim*dim) begin
                tile=offset/16; in_tile=offset%16;
                x=(tile%(dim/4))*4+in_tile%4;
                y=(tile/(dim/4))*4+in_tile/4;
                binding_index=y*16+x;
            end
            offset-=dim*dim;
        end
    end
endfunction

function automatic [31:0] binding_memory_word(input reg [63:0] addr);
    integer id, offset, dim, count, tile, word_in_tile;
    begin
        id = binding_resource(addr);
        if (id < 0 || addr[1:0] != 0)
            $fatal(1, "binding memory address outside fixtures: %h", addr);
        offset = (addr-binding_base(id))/4;
        binding_memory_word = 32'hxxxxxxxx;
        if (id>=2) begin
            if (offset<256)
                binding_memory_word=binding_texel(id,0,offset%16,offset/16);
            else
                for (integer b=0;b<4;b++)
                    binding_memory_word[b*8 +: 8]=binding_index(offset*4-1024+b);
        end else begin
            // Mips 1x1, 2x2, 4x4, 8x8, 16x16, padded to 4x4 tiles.
            for (integer level=4; level>=0; level=level-1) begin
                dim = 16 >> level;
                if (dim < 4) dim = 4;
                count = dim*dim;
                if (offset >= 0 && offset < count) begin
                    tile = offset/16;
                    word_in_tile = offset%16;
                    binding_memory_word = binding_texel(id, level,
                        (tile%(dim/4))*4 + word_in_tile%4,
                        (tile/(dim/4))*4 + word_in_tile/4);
                end
                offset = offset-count;
            end
        end
    end
endfunction

function automatic [127:0] binding_memory_line(input reg [63:0] addr);
    begin
        if (addr[3:0] != 0) $fatal(1, "unaligned binding memory line %h",addr);
        for (integer i=0; i<4; i=i+1)
            binding_memory_line[32*i +: 32] = binding_memory_word(addr+4*i);
    end
endfunction

function automatic [31:0] binding_lerp(input reg [31:0] a, b, input integer f);
    integer c;
    begin
        for (integer i=0; i<4; i=i+1) begin
            c=(a[i*8 +: 8]*(256-f)+b[i*8 +: 8]*f+128)/256;
            binding_lerp[i*8 +: 8]=c;
        end
    end
endfunction

function automatic [31:0] binding_sample(input integer id, u, v,
                                        input bit linear_filter);
    integer su, sv, x, y, fx, fy;
    reg [31:0] top, bottom;
    begin
        // Repeat in normalized Q17.15, including negative coordinates.
        su=((u%32768)+32768)%32768*16;
        sv=((v%32768)+32768)%32768*16;
        // Match the software sampler's texel centers, t = u * size - 0.5.
        // Wrap the two neighboring taps across the repeat boundary.
        if (linear_filter) begin
            su=(su+16*32768-16384)%(16*32768);
            sv=(sv+16*32768-16384)%(16*32768);
        end
        x=su/32768; y=sv/32768;
        fx=(su%32768)/128; fy=(sv%32768)/128;
        if (!linear_filter) binding_sample=binding_texel(id,0,x,y);
        else begin
            top=binding_lerp(binding_texel(id,0,x,y),
                binding_texel(id,0,(x+1)%16,y),fx);
            bottom=binding_lerp(binding_texel(id,0,x,(y+1)%16),
                binding_texel(id,0,(x+1)%16,(y+1)%16),fx);
            binding_sample=binding_lerp(top,bottom,fy);
        end
    end
endfunction
