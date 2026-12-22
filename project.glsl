    // One 64-lane workgroup per token. Each lane owns the same
    // coordinates in both passes, so the residual can be updated in place.
    case 43: {
        // p.a: residual row, p.b: 6656-float vector followed by its fp32 scale.
        float dot_product = 0.0;
        for (uint i = lane; i < p.c; i += 64)
            dot_product += readf(p.a+i) * readf(p.b+i);
        float coefficient = readf(p.b+p.c) * sum64(dot_product);
        for (uint i = lane; i < p.c; i += 64)
            put(p.a+i, readf(p.a+i) - coefficient * readf(p.b+i));
        break;
    }
