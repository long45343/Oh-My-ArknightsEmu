import sys

# Force sw_device=true in gfxstream WSI init to use SHM path instead of DMA-BUF
# This avoids the Intel driver crash with external memory import
path = "/home/charlesmiller/mesa-git/src/mesa/src/gfxstream/guest/vulkan/gfxstream_vk_wsi.cpp"
with open(path) as f:
    c = f.read()

old = '    const struct wsi_device_options options = {.sw_device = false};'
new = '    /* WORKAROUND: Use SHM path to avoid DMA-BUF export which crashes\n     * Intel GPU driver during external memory import on Windows host */\n    const struct wsi_device_options options = {.sw_device = true};'

if old not in c:
    print("ERROR: sw_device not found!")
    sys.exit(1)

c = c.replace(old, new, 1)

with open(path, "w") as f:
    f.write(c)
print("Patched force sw WSI")
