import sys

path = "/home/charlesmiller/mesa-git/src/mesa/src/gfxstream/guest/vulkan_enc/ResourceTracker.cpp"
with open(path) as f:
    c = f.read()

# Fix the usage stripping: after removing COLOR_ATTACHMENT and INPUT_ATTACHMENT,
# ensure usage isn't zero by adding TRANSFER_DST_BIT as a fallback
old = '''                localImageFormatInfo.usage &=
                    ~(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT);'''

new = '''                localImageFormatInfo.usage &=
                    ~(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT);
                // Ensure usage is not zero after stripping - LINEAR tiling must support transfer
                if (localImageFormatInfo.usage == 0) {
                    localImageFormatInfo.usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                                                 VK_IMAGE_USAGE_TRANSFER_DST_BIT;
                }'''

if old not in c:
    print("ERROR: old string not found!")
    sys.exit(1)

c = c.replace(old, new, 1)

with open(path, "w") as f:
    f.write(c)
print("Patched usage fix")
