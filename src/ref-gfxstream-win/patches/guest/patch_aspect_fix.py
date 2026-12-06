import sys

path = "/home/charlesmiller/mesa-git/src/mesa/src/gfxstream/guest/vulkan_enc/ResourceTracker.cpp"
with open(path) as f:
    c = f.read()

# Fix the aspect mask: when DRM format modifier is emulated with LINEAR tiling,
# we must use COLOR_BIT not MEMORY_PLANE_0_BIT_EXT because the host image is LINEAR
old = '''            const VkImageSubresource imageSubresource = {
                .aspectMask = (imageCreateInfo.tiling == VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT)
                                  ? VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT
                                  : VK_IMAGE_ASPECT_COLOR_BIT,
                .mipLevel = 0,
                .arrayLayer = 0,
            };
            VkSubresourceLayout subResourceLayout;
            enc->vkGetImageSubresourceLayout(device, dedicatedAllocInfoPtr->image,
                                             &imageSubresource, &subResourceLayout,
                                             true /* do lock */);'''

new = '''            // When DRM format modifier is emulated with LINEAR tiling, the host-side
            // image uses VK_IMAGE_TILING_LINEAR. We must query with COLOR_BIT
            // (not MEMORY_PLANE_0_BIT_EXT) because the host doesn't know about
            // the DRM modifier emulation.
            // If the image was created with DRM_FORMAT_MODIFIER_EXT tiling but the
            // host doesn't support DRM modifiers natively, we emulated it with LINEAR.
            // Always use COLOR_BIT in that case since the host image is LINEAR.
            const bool drmModEmulated = (imageCreateInfo.tiling == VK_IMAGE_TILING_DRM_FORMAT_MODIFIER_EXT);
            const VkImageSubresource imageSubresource = {
                .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
                .mipLevel = 0,
                .arrayLayer = 0,
            };
            mesa_loge("RESOURCE_DBG: getImageSubresourceLayout aspect=0x%x drmModEmulated=%d",
                      imageSubresource.aspectMask, drmModEmulated);
            VkSubresourceLayout subResourceLayout;
            enc->vkGetImageSubresourceLayout(device, dedicatedAllocInfoPtr->image,
                                             &imageSubresource, &subResourceLayout,
                                             true /* do lock */);
            mesa_loge("RESOURCE_DBG: subresource rowPitch=%u", (unsigned)subResourceLayout.rowPitch);'''

if old not in c:
    print("ERROR: aspect mask code not found!")
    sys.exit(1)

c = c.replace(old, new, 1)

with open(path, "w") as f:
    f.write(c)
print("Patched aspect fix")
