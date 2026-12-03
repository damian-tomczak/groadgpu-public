/* Shader helpers used by the pinned OpenGL 1.0 profile. */
#include "piglit-util-gl.h"
#include <stdarg.h>

static void require_glsl(void)
{
    if (piglit_get_gl_version() < 20 &&
        !(piglit_is_extension_supported("GL_ARB_shader_objects") &&
          piglit_is_extension_supported("GL_ARB_shading_language_100"))) {
        puts("GLSL not supported.");
        piglit_report_result(PIGLIT_SKIP);
    }
}

GLuint piglit_compile_shader_text(GLenum target, const char *text)
{
    require_glsl();
    GLuint shader = glCreateShader(target);
    glShaderSource(shader, 1, &text, NULL);
    glCompileShader(shader);
    GLint ok;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        GLint length = 0;
        glGetShaderiv(shader, GL_INFO_LOG_LENGTH, &length);
        char *log = length > 0 ? calloc(length, 1) : NULL;
        if (log)
            glGetShaderInfoLog(shader, length, NULL, log);
        fprintf(stderr, "Shader 0x%x failed to compile: %s\n%s\n",
                target, log ? log : "(no log)", text);
        free(log);
        glDeleteShader(shader);
        piglit_report_result(PIGLIT_FAIL);
    }
    return shader;
}

static GLuint link_program(GLuint program)
{
    glBindAttribLocation(program, 0, "piglit_vertex");
    glBindAttribLocation(program, 1, "piglit_texcoord");
    glLinkProgram(program);
    GLint ok;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    if (!ok) {
        GLint length = 0;
        glGetProgramiv(program, GL_INFO_LOG_LENGTH, &length);
        char *log = length > 0 ? calloc(length, 1) : NULL;
        if (log)
            glGetProgramInfoLog(program, length, NULL, log);
        fprintf(stderr, "Program link failed: %s\n", log ? log : "(no log)");
        free(log);
        glDeleteProgram(program);
        return 0;
    }
    return program;
}

GLint piglit_link_simple_program(GLint vs, GLint fs)
{
    require_glsl();
    GLuint program = glCreateProgram();
    if (vs)
        glAttachShader(program, vs);
    if (fs)
        glAttachShader(program, fs);
    return link_program(program);
}

GLint piglit_build_simple_program_multiple_shaders(GLenum target,
                                                   const char *source, ...)
{
    require_glsl();
    GLuint program = glCreateProgram();
    va_list args;
    va_start(args, source);
    while (target) {
        if (source) {
            GLuint shader = piglit_compile_shader_text(target, source);
            glAttachShader(program, shader);
            glDeleteShader(shader);
        }
        target = va_arg(args, GLenum);
        if (target)
            source = va_arg(args, const char *);
    }
    va_end(args);
    if (!link_program(program))
        piglit_report_result(PIGLIT_FAIL);
    return program;
}

GLint piglit_build_simple_program(const char *vs_source, const char *fs_source)
{
    return piglit_build_simple_program_multiple_shaders(
        GL_VERTEX_SHADER, vs_source, GL_FRAGMENT_SHADER, fs_source, 0);
}

GLuint piglit_compile_program(GLenum target, const char *text)
{
    GLuint program;
    GLint position = -1;
    glGenProgramsARB(1, &program);
    glBindProgramARB(target, program);
    glProgramStringARB(target, GL_PROGRAM_FORMAT_ASCII_ARB, strlen(text), text);
    glGetIntegerv(GL_PROGRAM_ERROR_POSITION_ARB, &position);
    GLenum error = glGetError();
    if (error != GL_NO_ERROR || position != -1) {
        const GLubyte *why = glGetString(GL_PROGRAM_ERROR_STRING_ARB);
        fprintf(stderr, "ARB program error 0x%x at %d: %s\n%s\n",
                error, position, why ? (const char *)why : "(no log)", text);
        piglit_report_result(PIGLIT_FAIL);
    }
    if (!glIsProgramARB(program)) {
        fprintf(stderr, "glIsProgramARB(%u) failed\n", program);
        piglit_report_result(PIGLIT_FAIL);
    }
    return program;
}
