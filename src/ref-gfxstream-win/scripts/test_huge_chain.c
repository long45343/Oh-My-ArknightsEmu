#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

static uint32_t g_ec;
static VkExtensionProperties *g_exts;

static int has_ext(const char *name) {
    for (uint32_t i = 0; i < g_ec; i++)
        if (strcmp(g_exts[i].extensionName, name) == 0) return 1;
    return 0;
}

int main() {
    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    VkInstance inst;
    vkCreateInstance(&ici, NULL, &inst);
    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);

    g_ec = 0;
    vkEnumerateDeviceExtensionProperties(pdev, NULL, &g_ec, NULL);
    g_exts = malloc(g_ec * sizeof(VkExtensionProperties));
    vkEnumerateDeviceExtensionProperties(pdev, NULL, &g_ec, g_exts);
    printf("Device has %d extensions\n", g_ec);

    /* Declare all structs upfront */
    VkPhysicalDeviceFeatures2 f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    VkPhysicalDeviceVulkan11Features f11 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES};
    VkPhysicalDeviceVulkan12Features f12 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    VkPhysicalDeviceVulkan13Features f13 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    VkPhysicalDeviceTransformFeedbackFeaturesEXT tf = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TRANSFORM_FEEDBACK_FEATURES_EXT};
    VkPhysicalDeviceConditionalRenderingFeaturesEXT cr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CONDITIONAL_RENDERING_FEATURES_EXT};
    VkPhysicalDeviceIndexTypeUint8FeaturesEXT idx8 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_INDEX_TYPE_UINT8_FEATURES_EXT};
    VkPhysicalDeviceVertexAttributeDivisorFeaturesEXT vdiv = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VERTEX_ATTRIBUTE_DIVISOR_FEATURES_EXT};
    VkPhysicalDeviceProvokingVertexFeaturesEXT pv = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT};
    VkPhysicalDeviceCustomBorderColorFeaturesEXT cbc = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicStateFeaturesEXT eds1 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT};
    VkPhysicalDeviceExtendedDynamicState2FeaturesEXT eds2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_2_FEATURES_EXT};
    VkPhysicalDeviceColorWriteEnableFeaturesEXT cwe = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT};
    VkPhysicalDeviceDepthClipEnableFeaturesEXT dce = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT};
    VkPhysicalDevice4444FormatsFeaturesEXT f4444 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_4444_FORMATS_FEATURES_EXT};
    VkPhysicalDevicePrimitiveTopologyListRestartFeaturesEXT ptlr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT};
    VkPhysicalDevicePrimitivesGeneratedQueryFeaturesEXT pgq = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVES_GENERATED_QUERY_FEATURES_EXT};
    VkPhysicalDeviceLineRasterizationFeaturesEXT lr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_LINE_RASTERIZATION_FEATURES_EXT};
    VkPhysicalDevicePipelineExecutablePropertiesFeaturesKHR pep = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_EXECUTABLE_PROPERTIES_FEATURES_KHR};
    VkPhysicalDeviceRobustness2FeaturesEXT rb2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT};
    VkPhysicalDeviceImageRobustnessFeaturesEXT irb = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES_EXT};
    VkPhysicalDeviceDepthClipControlFeaturesEXT dcc = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_CONTROL_FEATURES_EXT};
    VkPhysicalDeviceShaderClockFeaturesKHR sck = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_CLOCK_FEATURES_KHR};
    VkPhysicalDeviceNonSeamlessCubeMapFeaturesEXT nsm = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_NON_SEAMLESS_CUBE_MAP_FEATURES_EXT};
    VkPhysicalDeviceBorderColorSwizzleFeaturesEXT bcs = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BORDER_COLOR_SWIZZLE_FEATURES_EXT};
    VkPhysicalDeviceFragmentShaderInterlockFeaturesEXT fsi = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FRAGMENT_SHADER_INTERLOCK_FEATURES_EXT};
    VkPhysicalDeviceMultisampledRenderToSingleSampledFeaturesEXT msrtss = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MULTISAMPLED_RENDER_TO_SINGLE_SAMPLED_FEATURES_EXT};
    VkPhysicalDeviceImagelessFramebufferFeaturesKHR imgless = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGELESS_FRAMEBUFFER_FEATURES_KHR};
    VkPhysicalDeviceSynchronization2FeaturesKHR sync2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SYNCHRONIZATION_2_FEATURES_KHR};
    VkPhysicalDeviceDynamicRenderingFeaturesKHR dynr = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DYNAMIC_RENDERING_FEATURES_KHR};
    VkPhysicalDeviceBufferDeviceAddressFeaturesKHR bda = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES_KHR};
    VkPhysicalDeviceMemoryPriorityFeaturesEXT memprio = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PRIORITY_FEATURES_EXT};
    VkPhysicalDevicePageableDeviceLocalMemoryFeaturesEXT mempage = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PAGEABLE_DEVICE_LOCAL_MEMORY_FEATURES_EXT};
    VkPhysicalDeviceShaderAtomicFloatFeaturesEXT atomfloat = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_FLOAT_FEATURES_EXT};
    VkPhysicalDeviceShaderAtomicInt64FeaturesKHR atomint64 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES_KHR};
    VkPhysicalDevice8BitStorageFeaturesKHR storage8 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_8BIT_STORAGE_FEATURES_KHR};
    VkPhysicalDevice16BitStorageFeaturesKHR storage16 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES_KHR};
    VkPhysicalDeviceImage2DViewOf3DFeaturesEXT view2d = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_2D_VIEW_OF_3D_FEATURES_EXT};
    VkPhysicalDeviceMaintenance4FeaturesKHR maint4 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_FEATURES_KHR};
    VkPhysicalDeviceMaintenance5FeaturesKHR maint5 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_5_FEATURES_KHR};
    VkPhysicalDeviceDepthClampZeroOneFeaturesEXT dczo = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLAMP_ZERO_ONE_FEATURES_EXT};

    int n = 0;

    /* Always add core version features */
#define CHAIN(s) do { s.pNext = f2.pNext; f2.pNext = &s; n++; } while(0)
#define CHAIN_IF(s, ext) do { if (has_ext(ext)) { CHAIN(s); printf("  + %s\n", ext); } } while(0)

    CHAIN(f11); CHAIN(f12); CHAIN(f13);

    CHAIN_IF(tf, "VK_EXT_transform_feedback");
    CHAIN_IF(cr, "VK_EXT_conditional_rendering");
    CHAIN_IF(idx8, "VK_EXT_index_type_uint8");
    CHAIN_IF(vdiv, "VK_EXT_vertex_attribute_divisor");
    CHAIN_IF(pv, "VK_EXT_provoking_vertex");
    CHAIN_IF(cbc, "VK_EXT_custom_border_color");
    CHAIN_IF(eds1, "VK_EXT_extended_dynamic_state");
    CHAIN_IF(eds2, "VK_EXT_extended_dynamic_state2");
    CHAIN_IF(cwe, "VK_EXT_color_write_enable");
    CHAIN_IF(dce, "VK_EXT_depth_clip_enable");
    CHAIN_IF(f4444, "VK_EXT_4444_formats");
    CHAIN_IF(ptlr, "VK_EXT_primitive_topology_list_restart");
    CHAIN_IF(pgq, "VK_EXT_primitives_generated_query");
    CHAIN_IF(lr, "VK_EXT_line_rasterization");
    CHAIN_IF(pep, "VK_KHR_pipeline_executable_properties");
    CHAIN_IF(rb2, "VK_EXT_robustness2");
    CHAIN_IF(irb, "VK_EXT_image_robustness");
    CHAIN_IF(dcc, "VK_EXT_depth_clip_control");
    CHAIN_IF(sck, "VK_KHR_shader_clock");
    CHAIN_IF(nsm, "VK_EXT_non_seamless_cube_map");
    CHAIN_IF(bcs, "VK_EXT_border_color_swizzle");
    CHAIN_IF(fsi, "VK_EXT_fragment_shader_interlock");
    CHAIN_IF(msrtss, "VK_EXT_multisampled_render_to_single_sampled");
    CHAIN_IF(imgless, "VK_KHR_imageless_framebuffer");
    CHAIN_IF(sync2, "VK_KHR_synchronization2");
    CHAIN_IF(dynr, "VK_KHR_dynamic_rendering");
    CHAIN_IF(bda, "VK_KHR_buffer_device_address");
    CHAIN_IF(memprio, "VK_EXT_memory_priority");
    CHAIN_IF(mempage, "VK_EXT_pageable_device_local_memory");
    CHAIN_IF(atomfloat, "VK_EXT_shader_atomic_float");
    CHAIN_IF(atomint64, "VK_KHR_shader_atomic_int64");
    CHAIN_IF(storage8, "VK_KHR_8bit_storage");
    CHAIN_IF(storage16, "VK_KHR_16bit_storage");
    CHAIN_IF(view2d, "VK_EXT_image_2d_view_of_3d");
    CHAIN_IF(maint4, "VK_KHR_maintenance4");
    CHAIN_IF(maint5, "VK_KHR_maintenance5");
    CHAIN_IF(dczo, "VK_EXT_depth_clamp_zero_one");

    free(g_exts);

    printf("\nChain has %d feature structs\n", n);
    printf("Calling vkGetPhysicalDeviceFeatures2...\n"); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK!\n"); fflush(stdout);

    printf("ALL DONE\n");
    return 0;
}
