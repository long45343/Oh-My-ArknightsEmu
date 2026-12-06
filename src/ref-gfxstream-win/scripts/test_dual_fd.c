#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <vulkan/vulkan.h>
#include <drm/drm.h>

int main(int argc, char **argv) {
    int keep_fd = (argc > 1 && strcmp(argv[1], "keep") == 0);
    int do_version = (argc > 1 && strcmp(argv[1], "version") == 0);

    printf("Opening /dev/dri/renderD128 like DRI loader...\n");
    int fd1 = open("/dev/dri/renderD128", O_RDWR | O_CLOEXEC);
    if (fd1 < 0) { perror("open"); return 1; }
    printf("fd1 = %d\n", fd1);

    if (do_version) {
        struct drm_version ver = {0};
        printf("Doing DRM_IOCTL_VERSION on fd1...\n");
        ioctl(fd1, DRM_IOCTL_VERSION, &ver);
        printf("DRM version done\n");
    }

    if (!keep_fd) {
        printf("Closing fd1\n");
        close(fd1);
    } else {
        printf("Keeping fd1 open\n");
    }

    printf("Now calling Vulkan via ICD...\n"); fflush(stdout);

    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    VkInstance inst;
    vkCreateInstance(&ici, NULL, &inst);

    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);

    printf("Calling vkGetPhysicalDeviceFeatures2 with big chain...\n"); fflush(stdout);

    VkPhysicalDeviceFeatures2 f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    VkPhysicalDeviceVulkan11Features f11 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES};
    VkPhysicalDeviceVulkan12Features f12 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    VkPhysicalDeviceVulkan13Features f13 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    VkPhysicalDeviceTransformFeedbackFeaturesEXT tf = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TRANSFORM_FEEDBACK_FEATURES_EXT};
    VkPhysicalDeviceProvokingVertexFeaturesEXT pv = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT};
    VkPhysicalDeviceCustomBorderColorFeaturesEXT cbc = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicStateFeaturesEXT eds1 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicState2FeaturesEXT eds2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_2_FEATURES_EXT};
    VkPhysicalDeviceDepthClipEnableFeaturesEXT dce = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT};
    VkPhysicalDeviceLineRasterizationFeaturesEXT lr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_LINE_RASTERIZATION_FEATURES_EXT};
    VkPhysicalDevicePrimitivesGeneratedQueryFeaturesEXT pgq = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVES_GENERATED_QUERY_FEATURES_EXT};

    f2.pNext = &f11;
    f11.pNext = &f12;
    f12.pNext = &f13;
    f13.pNext = &tf;
    tf.pNext = &pv;
    pv.pNext = &cbc;
    cbc.pNext = &eds1;
    eds1.pNext = &eds2;
    eds2.pNext = &dce;
    dce.pNext = &lr;
    lr.pNext = &pgq;

    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK!\n"); fflush(stdout);

    if (keep_fd) close(fd1);
    printf("ALL DONE\n");
    return 0;
}
