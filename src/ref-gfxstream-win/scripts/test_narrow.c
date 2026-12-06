#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

void build_chain(VkPhysicalDeviceFeatures2 *f2, void *storage) {
    /* Use the storage area for all the structs */
    typedef struct {
        VkPhysicalDeviceVulkan11Features f11;
        VkPhysicalDeviceVulkan12Features f12;
        VkPhysicalDeviceVulkan13Features f13;
        VkPhysicalDevicePipelineExecutablePropertiesFeaturesKHR pep;
        VkPhysicalDeviceProvokingVertexFeaturesEXT pv;
        VkPhysicalDeviceTransformFeedbackFeaturesEXT tf;
        VkPhysicalDeviceIndexTypeUint8FeaturesEXT idx8;
        VkPhysicalDeviceVertexAttributeDivisorFeaturesEXT vdiv;
        VkPhysicalDeviceCustomBorderColorFeaturesEXT cbc;
        VkPhysicalDeviceExtendedDynamicStateFeaturesEXT eds1;
        VkPhysicalDeviceExtendedDynamicState2FeaturesEXT eds2;
        VkPhysicalDeviceColorWriteEnableFeaturesEXT cwe;
        VkPhysicalDevice4444FormatsFeaturesEXT f4444;
        VkPhysicalDevicePrimitivesGeneratedQueryFeaturesEXT pgq;
        VkPhysicalDeviceLineRasterizationFeaturesEXT lr;
        VkPhysicalDevicePrimitiveTopologyListRestartFeaturesEXT ptlr;
        VkPhysicalDeviceDepthClipEnableFeaturesEXT dce;
    } S;
    S *s = (S*)storage;
    memset(s, 0, sizeof(S));

    s->f11.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES;
    s->f12.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
    s->f13.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES;
    s->pep.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PIPELINE_EXECUTABLE_PROPERTIES_FEATURES_KHR;
    s->pv.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT;
    s->tf.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TRANSFORM_FEEDBACK_FEATURES_EXT;
    s->idx8.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_INDEX_TYPE_UINT8_FEATURES_EXT;
    s->vdiv.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VERTEX_ATTRIBUTE_DIVISOR_FEATURES_EXT;
    s->cbc.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT;
    s->eds1.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT;
    s->eds2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_2_FEATURES_EXT;
    s->cwe.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT;
    s->f4444.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_4444_FORMATS_FEATURES_EXT;
    s->pgq.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVES_GENERATED_QUERY_FEATURES_EXT;
    s->lr.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_LINE_RASTERIZATION_FEATURES_EXT;
    s->ptlr.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT;
    s->dce.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT;

    f2->pNext = &s->dce;
    s->dce.pNext = &s->ptlr;
    s->ptlr.pNext = &s->lr;
    s->lr.pNext = &s->pgq;
    s->pgq.pNext = &s->f4444;
    s->f4444.pNext = &s->cwe;
    s->cwe.pNext = &s->eds2;
    s->eds2.pNext = &s->eds1;
    s->eds1.pNext = &s->cbc;
    s->cbc.pNext = &s->vdiv;
    s->vdiv.pNext = &s->idx8;
    s->idx8.pNext = &s->tf;
    s->tf.pNext = &s->pv;
    s->pv.pNext = &s->pep;
    s->pep.pNext = &s->f13;
    s->f13.pNext = &s->f12;
    s->f12.pNext = &s->f11;
}

int test(const char *label, int nexts, const char **exts) {
    printf("%s: ", label); fflush(stdout);

    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    ici.enabledExtensionCount = nexts;
    ici.ppEnabledExtensionNames = exts;
    VkInstance inst;
    VkResult r = vkCreateInstance(&ici, NULL, &inst);
    if (r) { printf("CreateInstance=%d\n", r); return 0; }

    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);

    char storage[4096];
    VkPhysicalDeviceFeatures2 f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    build_chain(&f2, storage);

    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);
    vkDestroyInstance(inst, NULL);
    return 1;
}

int main() {
    const char *e_debug[] = {"VK_EXT_debug_utils"};
    const char *e_props2[] = {"VK_KHR_get_physical_device_properties2"};
    const char *e_extmem[] = {"VK_KHR_external_memory_capabilities"};
    const char *e_extsem[] = {"VK_KHR_external_semaphore_capabilities"};
    const char *e_surf[] = {"VK_KHR_surface"};
    const char *e_wl[] = {"VK_KHR_surface", "VK_KHR_wayland_surface"};

    test("no extensions", 0, NULL);
    test("debug_utils", 1, e_debug);
    test("get_phys_dev_props2", 1, e_props2);
    test("ext_mem_caps", 1, e_extmem);
    test("ext_sem_caps", 1, e_extsem);
    test("surface", 1, e_surf);
    test("surface+wayland", 2, e_wl);

    /* Combos */
    const char *e_2a[] = {"VK_EXT_debug_utils", "VK_KHR_external_memory_capabilities"};
    test("debug+extmem", 2, e_2a);

    const char *e_2b[] = {"VK_KHR_get_physical_device_properties2", "VK_KHR_external_memory_capabilities"};
    test("props2+extmem", 2, e_2b);

    const char *e_3[] = {"VK_KHR_get_physical_device_properties2", "VK_KHR_external_memory_capabilities", "VK_KHR_external_semaphore_capabilities"};
    test("props2+extmem+extsem", 3, e_3);

    const char *e_4[] = {"VK_KHR_get_physical_device_properties2", "VK_KHR_external_memory_capabilities", "VK_KHR_external_semaphore_capabilities", "VK_KHR_surface"};
    test("props2+extmem+extsem+surf", 4, e_4);

    const char *e_all[] = {"VK_EXT_debug_utils", "VK_KHR_get_physical_device_properties2", "VK_KHR_external_memory_capabilities", "VK_KHR_external_semaphore_capabilities", "VK_KHR_surface", "VK_KHR_wayland_surface"};
    test("ALL 6", 6, e_all);

    printf("ALL TESTS DONE\n");
    return 0;
}
