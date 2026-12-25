#pragma once

#ifdef NEMUEXTERNALRENDERERIPC_EXPORTS
#define EXTERNALRENDERERAPI __declspec(dllexport)
#else
#define EXTERNALRENDERERAPI
#endif

#ifdef __cplusplus
extern "C" {
#endif

/*
 * @path: emulator install path, utf16 format.
 * @index: multi-instance index num.
 * @return: >0 when connect success, 0 when fail.
 */
EXTERNALRENDERERAPI int nemu_connect(const wchar_t* path, int index);

/*
 * disconnect handle.
 */
EXTERNALRENDERERAPI void nemu_disconnect(int handle);

/*
 * get pkg display id when 'keep-alive' is on. otherwise returns 0.
 * @return: <0 on fail, >=0 valid display id.
 */
EXTERNALRENDERERAPI int nemu_get_display_id(int handle, const char* pkg, int appIndex);

/*
 * Call twice to get valid pixels:
 * 1) buffer_size == 0 -> returns valid *width and *height.
 * 2) buffer_size >= 4 * width * height -> writes RGBA8888 (GL bottom-up) pixels.
 * @return: 0 on success, >0 on fail.
 */
EXTERNALRENDERERAPI int nemu_capture_display(int handle, unsigned int displayid, int buffer_size,
                                             int* width, int* height, unsigned char* pixels);

/*
 * Input APIs (exported for MuMu12 ABI compatibility; wired to crosvm Named Pipe in M5.2).
 * @return: 0 on success, >0 on fail.
 */
EXTERNALRENDERERAPI int nemu_input_text(int handle, int size, const char* buf);
EXTERNALRENDERERAPI int nemu_input_event_touch_down(int handle, int displayid, int x_point,
                                                    int y_point);
EXTERNALRENDERERAPI int nemu_input_event_touch_up(int handle, int displayid);
EXTERNALRENDERERAPI int nemu_input_event_key_down(int handle, int displayid, int key_code);
EXTERNALRENDERERAPI int nemu_input_event_key_up(int handle, int displayid, int key_code);
EXTERNALRENDERERAPI int nemu_input_event_finger_touch_down(int handle, int displayid, int finger_id,
                                                           int x_point, int y_point);
EXTERNALRENDERERAPI int nemu_input_event_finger_touch_up(int handle, int displayid, int slot_id);

#ifdef __cplusplus
}
#endif
