#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

void test_with_exts(const char *label, int nexts, const char **exts) {
    printf("=== %s ===\n", label); fflush(stdout);

    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    ici.enabledExtensionCount = nexts;
    ici.ppEnabledExtensionNames = exts;

    VkInstance inst;
    VkResult r = vkCreateInstance(&ici, NULL, &inst);
    if (r != VK_SUCCESS) { printf("CreateInstance failed: %d\n", r); return; }

    uint32_t pc = 1;
    VkPhysicalDevice pdev;
    vkEnumeratePhysicalDevices(inst, &pc, &pdev);

    /* Simple features2 call */
    VkPhysicalDeviceFeatures2 f2 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    VkPhysicalDeviceVulkan12Features f12 = {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    f2.pNext = &f12;

    printf("  vkGetPhysicalDeviceFeatures2... "); fflush(stdout);
    vkGetPhysicalDeviceFeatures2(pdev, &f2);
    printf("OK\n"); fflush(stdout);

    vkDestroyInstance(inst, NULL);
}

int main() {
    const char *e1[] = {"VK_EXT_debug_utils"};
    test_with_exts("debug_utils only", 1, e1);

    const char *e2[] = {"VK_KHR_get_physical_device_properties2"};
    test_with_exts("get_phys_dev_props2 only", 1, e2);

    const char *e3[] = {"VK_KHR_external_memory_capabilities"};
    test_with_exts("external_memory_caps only", 1, e3);

    const char *e4[] = {"VK_KHR_external_semaphore_capabilities"};
    test_with_exts("external_semaphore_caps only", 1, e4);

    const char *e5[] = {"VK_KHR_surface"};
    test_with_exts("surface only", 1, e5);

    const char *e6[] = {"VK_KHR_surface", "VK_KHR_wayland_surface"};
    test_with_exts("surface + wayland", 2, e6);

    printf("ALL TESTS DONE\n");
    return 0;
}
