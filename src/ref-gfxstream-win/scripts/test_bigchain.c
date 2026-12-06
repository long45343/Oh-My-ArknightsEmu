#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

int main() {
    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    VkInstance inst;
    vkCreateInstance(&ici, NULL, &inst);
    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);

    VkPhysicalDeviceFeatures2 f2;
    VkPhysicalDeviceVulkan11Features f11;
    VkPhysicalDeviceVulkan12Features f12;
    VkPhysicalDeviceVulkan13Features f13;
    VkPhysicalDeviceTransformFeedbackFeaturesEXT tf;
    VkPhysicalDeviceIndexTypeUint8FeaturesEXT idx8;
    VkPhysicalDeviceProvokingVertexFeaturesEXT pv;
    VkPhysicalDeviceCustomBorderColorFeaturesEXT cbc;
    VkPhysicalDeviceExtendedDynamicStateFeaturesEXT eds1;
    VkPhysicalDeviceExtendedDynamicState2FeaturesEXT eds2;
    VkPhysicalDeviceColorWriteEnableFeaturesEXT cwe;
    VkPhysicalDeviceDepthClipEnableFeaturesEXT dce;
    VkPhysicalDevice4444FormatsFeaturesEXT f4444;
    VkPhysicalDevicePrimitiveTopologyListRestartFeaturesEXT ptlr;
    VkPhysicalDevicePrimitivesGeneratedQueryFeaturesEXT pgq;
    VkPhysicalDeviceLineRasterizationFeaturesEXT lr;
    VkPhysicalDevicePipelineExecutablePropertiesFeaturesKHR pep;
    VkPhysicalDeviceConditionalRenderingFeaturesEXT cr;
    VkPhysicalDeviceVertexAttributeDivisorFeaturesEXT vdiv;
    VkPhysicalDeviceRobustness2FeaturesEXT rb2;
    VkPhysicalDeviceImageRobustnessFeaturesEXT irb;
    VkPhysicalDeviceDepthClipControlFeaturesEXT dcc;
    VkPhysicalDeviceShaderClockFeaturesKHR sck;
    VkPhysicalDeviceNonSeamlessCubeMapFeaturesEXT nsm;
    VkPhysicalDeviceBorderColorSwizzleFeaturesEXT bcs;
    VkPhysicalDeviceFragmentShaderInterlockFeaturesEXT fsi;

#define INIT(s, stype) memset(&s, 0, sizeof(s)); s.sType = stype;
#define CHAIN(s, head) s.pNext = head.pNext; head.pNext = &s;

    memset(&f2, 0, sizeof(f2));
    f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
    f2.pNext = NULL;

    printf("Test: base Features2... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(f11, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES);
    CHAIN(f11, f2);
    printf("Test: +Vulkan11... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(f12, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES);
    CHAIN(f12, f2);
    printf("Test: +Vulkan12... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(f13, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES);
    CHAIN(f13, f2);
    printf("Test: +Vulkan13... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(tf, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TRANSFORM_FEEDBACK_FEATURES_EXT);
    CHAIN(tf, f2);
    printf("Test: +TransformFeedback... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(idx8, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_INDEX_TYPE_UINT8_FEATURES_EXT);
    CHAIN(idx8, f2);
    printf("Test: +IndexTypeUint8... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(pv, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT);
    CHAIN(pv, f2);
    printf("Test: +ProvokingVertex... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(cbc, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT);
    CHAIN(cbc, f2);
    printf("Test: +CustomBorderColor... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(eds1, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT);
    CHAIN(eds1, f2);
    printf("Test: +ExtDynState1... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(eds2, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_2_FEATURES_EXT);
    CHAIN(eds2, f2);
    printf("Test: +ExtDynState2... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(cwe, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT);
    CHAIN(cwe, f2);
    printf("Test: +ColorWriteEnable... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(dce, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT);
    CHAIN(dce, f2);
    printf("Test: +DepthClipEnable... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(f4444, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_4444_FORMATS_FEATURES_EXT);
    CHAIN(f4444, f2);
    printf("Test: +4444Formats... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(ptlr, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT);
    CHAIN(ptlr, f2);
    printf("Test: +PrimTopologyListRestart... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(pgq, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVES_GENERATED_QUERY_FEATURES_EXT);
    CHAIN(pgq, f2);
    printf("Test: +PrimitivesGeneratedQuery... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(lr, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_LINE_RASTERIZATION_FEATURES_EXT);
    CHAIN(lr, f2);
    printf("Test: +LineRasterization... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(pep, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_EXECUTABLE_PROPERTIES_FEATURES_KHR);
    CHAIN(pep, f2);
    printf("Test: +PipelineExecProps... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(cr, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CONDITIONAL_RENDERING_FEATURES_EXT);
    CHAIN(cr, f2);
    printf("Test: +ConditionalRendering... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(vdiv, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VERTEX_ATTRIBUTE_DIVISOR_FEATURES_EXT);
    CHAIN(vdiv, f2);
    printf("Test: +VertexAttrDivisor... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(rb2, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT);
    CHAIN(rb2, f2);
    printf("Test: +Robustness2... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(irb, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_ROBUSTNESS_FEATURES_EXT);
    CHAIN(irb, f2);
    printf("Test: +ImageRobustness... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(dcc, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_CONTROL_FEATURES_EXT);
    CHAIN(dcc, f2);
    printf("Test: +DepthClipControl... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(sck, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_CLOCK_FEATURES_KHR);
    CHAIN(sck, f2);
    printf("Test: +ShaderClock... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(nsm, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_NON_SEAMLESS_CUBE_MAP_FEATURES_EXT);
    CHAIN(nsm, f2);
    printf("Test: +NonSeamlessCubeMap... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(bcs, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BORDER_COLOR_SWIZZLE_FEATURES_EXT);
    CHAIN(bcs, f2);
    printf("Test: +BorderColorSwizzle... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    INIT(fsi, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FRAGMENT_SHADER_INTERLOCK_FEATURES_EXT);
    CHAIN(fsi, f2);
    printf("Test: +FragShaderInterlock... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    printf("ALL DONE\n");
    return 0;
}
