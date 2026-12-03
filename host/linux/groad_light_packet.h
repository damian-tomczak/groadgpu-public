#ifndef GROAD_LIGHT_PACKET_H
#define GROAD_LIGHT_PACKET_H

/* KU5P fixed-function vertex lighting operands. Each input is signed Q16.16
 * except the flags and the positional-light selector. Colors are in RGB(A)
 * channel order in consecutive words. Unused and reserved words are zero. */
enum groad_light_word {
    GROAD_LIGHT_FLAGS = 0,
    GROAD_LIGHT_EYE = 1,
    GROAD_LIGHT_NORMAL = 4,
    GROAD_LIGHT_SCENE_AMBIENT = 7,
    GROAD_LIGHT_MAT_DIFFUSE = 10,
    GROAD_LIGHT_MAT_AMBIENT = 14,
    GROAD_LIGHT_MAT_SPECULAR = 17,
    GROAD_LIGHT_MAT_EMISSION = 20,
    GROAD_LIGHT_MAT_SHININESS = 23,
    GROAD_LIGHT_ARRAY = 32,
    GROAD_LIGHT_STRIDE = 24,
    GROAD_LIGHT_PACKET_WORDS = GROAD_LIGHT_ARRAY + 8 * GROAD_LIGHT_STRIDE,
};

enum groad_light_source_word {
    GROAD_LS_POSITION = 0,
    GROAD_LS_POSITIONAL = 3,
    GROAD_LS_AMBIENT = 4,
    GROAD_LS_DIFFUSE = 7,
    GROAD_LS_SPECULAR = 10,
    GROAD_LS_SPOT_AXIS = 13,
    GROAD_LS_SPOT_COS = 16,
    GROAD_LS_SPOT_EXPONENT = 17,
    GROAD_LS_ATTEN_CONSTANT = 18,
    GROAD_LS_ATTEN_LINEAR = 19,
    GROAD_LS_ATTEN_QUADRATIC = 20,
};

#define GROAD_LIGHT_NORMALIZE    (1u << 8)
#define GROAD_LIGHT_LOCAL_VIEWER (1u << 9)
#define GROAD_LIGHT_BACK_NORMAL  (1u << 10)

#endif
