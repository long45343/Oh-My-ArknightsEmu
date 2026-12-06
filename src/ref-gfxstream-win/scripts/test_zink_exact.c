#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

int main() {
    /* Create instance with the SAME extensions Zink uses */
    const char *inst_exts[] = {
        "VK_EXT_debug_utils",
        "VK_KHR_get_physical_device_properties2",
        "VK_KHR_external_memory_capabilities",
        "VK_KHR_external_semaphore_capabilities",
        "VK_KHR_surface",
        "VK_KHR_wayland_surface",
    };

    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    ici.enabledExtensionCount = 6;
    ici.ppEnabledExtensionNames = inst_exts;

    VkInstance inst;
    VkResult r = vkCreateInstance(&ici, NULL, &inst);
    printf("vkCreateInstance (with Zink extensions) = %d\n", r);
    if (r != VK_SUCCESS) {
        /* Try without surface extensions */
        ici.enabledExtensionCount = 4;
        r = vkCreateInstance(&ici, NULL, &inst);
        printf("vkCreateInstance (reduced) = %d\n", r);
        if (r != VK_SUCCESS) {
            ici.enabledExtensionCount = 0;
            r = vkCreateInstance(&ici, NULL, &inst);
            printf("vkCreateInstance (bare) = %d\n", r);
        }
    }
    fflush(stdout);

    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);
    printf("Got physical device\n"); fflush(stdout);

    /* GetPhysicalDeviceMemoryProperties - Zink does this before features */
    VkPhysicalDeviceMemoryProperties memprops;
    vkGetPhysicalDeviceMemoryProperties(pdev, &memprops);
    printf("MemoryProperties: %d types, %d heaps\n", memprops.memoryTypeCount, memprops.memoryHeapCount);
    fflush(stdout);

    /* EnumerateDeviceExtensionProperties - same as Zink */
    uint32_t ec = 0;
    vkEnumerateDeviceExtensionProperties(pdev, NULL, &ec, NULL);
    VkExtensionProperties *exts = malloc(ec * sizeof(VkExtensionProperties));
    vkEnumerateDeviceExtensionProperties(pdev, NULL, &ec, exts);
    printf("Got %d device extensions\n", ec); fflush(stdout);

    /* Build EXACT same chain as Zink's 17 structs */
    VkPhysicalDeviceFeatures2 f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    VkPhysicalDeviceVulkan11Features f11 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES};
    VkPhysicalDeviceVulkan12Features f12 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    VkPhysicalDeviceVulkan13Features f13 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    VkPhysicalDevicePipelineExecutablePropertiesFeaturesKHR pep = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_EXECUTABLE_PROPERTIES_FEATURES_KHR};
    VkPhysicalDeviceProvokingVertexFeaturesEXT pv = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT};
    VkPhysicalDeviceTransformFeedbackFeaturesEXT tf = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TRANSFORM_FEEDBACK_FEATURES_EXT};
    VkPhysicalDeviceIndexTypeUint8FeaturesEXT idx8 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_INDEX_TYPE_UINT8_FEATURES_EXT};
    VkPhysicalDeviceVertexAttributeDivisorFeaturesEXT vdiv = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VERTEX_ATTRIBUTE_DIVISOR_FEATURES_EXT};
    VkPhysicalDeviceCustomBorderColorFeaturesEXT cbc = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicStateFeaturesEXT eds1 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicState2FeaturesEXT eds2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_2_FEATURES_EXT};
    VkPhysicalDeviceColorWriteEnableFeaturesEXT cwe = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT};
    VkPhysicalDevice4444FormatsFeaturesEXT f4444 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_4444_FORMATS_FEATURES_EXT};
    VkPhysicalDevicePrimitivesGeneratedQueryFeaturesEXT pgq = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVES_GENERATED_QUERY_FEATURES_EXT};
    VkPhysicalDeviceLineRasterizationFeaturesEXT lr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_LINE_RASTERIZATION_FEATURES_EXT};
    VkPhysicalDevicePrimitiveTopologyListRestartFeaturesEXT ptlr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT};
    VkPhysicalDeviceDepthClipEnableFeaturesEXT dce = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT};

    /* Chain in same order as Zink (reverse of pNext links): dce→ptlr→lr→pgq→... */
    f2.pNext = &dce;
    dce.pNext = &ptlr;
    ptlr.pNext = &lr;
    lr.pNext = &pgq;
    pgq.pNext = &f4444;
    f4444.pNext = &cwe;
    cwe.pNext = &eds2;
    eds2.pNext = &eds1;
    eds1.pNext = &cbc;
    cbc.pNext = &vdiv;
    vdiv.pNext = &idx8;
    idx8.pNext = &tf;
    tf.pNext = &pv;
    pv.pNext = &pep;
    pep.pNext = &f13;
    f13.pNext = &f12;
    f12.pNext = &f11;

    printf("Calling vkGetPhysicalDeviceFeatures2 (17 pNext, Zink-exact)...\n"); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK!\n"); fflush(stdout);

    free(exts);
    printf("ALL DONE\n");
    return 0;
}
