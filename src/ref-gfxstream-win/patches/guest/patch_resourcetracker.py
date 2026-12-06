import sys

path = "/home/charlesmiller/mesa-git/src/mesa/src/gfxstream/guest/vulkan_enc/ResourceTracker.cpp"
with open(path) as f:
    c = f.read()

# In the DRM modifier emulation path, after filtering the DRM modifier info,
# also filter the external image format info before sending to host.
# The external memory properties will be filled in locally after the host query.
old = '''            if (drmFmtMod->drmFormatModifier == DRM_FORMAT_MOD_LINEAR) {
                // Remove the drmFmtMod from the localImageFormatInfo
                vk_filter_struct(&localImageFormatInfo,
                                 PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT);
                mesa_logd(
                    "getPhysicalDeviceImageFormatProperties2: emulating DRM_FORMAT_MOD_LINEAR with "
                    "VK_IMAGE_TILING_LINEAR");
                localImageFormatInfo.tiling = VK_IMAGE_TILING_LINEAR;
                localImageFormatInfo.usage &=
                    ~(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT);'''

new = '''            if (drmFmtMod->drmFormatModifier == DRM_FORMAT_MOD_LINEAR) {
                // Remove the drmFmtMod from the localImageFormatInfo
                vk_filter_struct(&localImageFormatInfo,
                                 PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT);
                // Also remove external image format info - the host (Windows) doesn't
                // support DMA_BUF handle type. We handle external memory locally.
                vk_filter_struct(&localImageFormatInfo,
                                 PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO);
                mesa_logd(
                    "getPhysicalDeviceImageFormatProperties2: emulating DRM_FORMAT_MOD_LINEAR with "
                    "VK_IMAGE_TILING_LINEAR");
                localImageFormatInfo.tiling = VK_IMAGE_TILING_LINEAR;
                localImageFormatInfo.usage &=
                    ~(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT);'''

if old not in c:
    print("ERROR: old string not found!")
    sys.exit(1)

c = c.replace(old, new, 1)

with open(path, "w") as f:
    f.write(c)
print("Patched ResourceTracker.cpp")
