#define _GNU_SOURCE
#include <stdio.h>
#include <dlfcn.h>
#include <vulkan/vulkan.h>

typedef void (*PFN_vkGetPhysicalDeviceFeatures2_t)(VkPhysicalDevice, VkPhysicalDeviceFeatures2*);

void vkGetPhysicalDeviceFeatures2(VkPhysicalDevice pdev, VkPhysicalDeviceFeatures2* pFeatures) {
    /* Walk and log the pNext chain */
    fprintf(stderr, "INTERCEPT: vkGetPhysicalDeviceFeatures2 called, pNext chain:\n");
    int count = 0;
    VkBaseOutStructure *s = (VkBaseOutStructure*)pFeatures->pNext;
    while (s) {
        fprintf(stderr, "  [%d] sType = %d\n", count, s->sType);
        count++;
        s = s->pNext;
    }
    fprintf(stderr, "INTERCEPT: total %d pNext structs\n", count);
    fflush(stderr);

    /* Call the real function */
    PFN_vkGetPhysicalDeviceFeatures2_t real_fn = (PFN_vkGetPhysicalDeviceFeatures2_t)dlsym(RTLD_NEXT, "vkGetPhysicalDeviceFeatures2");
    if (real_fn) {
        real_fn(pdev, pFeatures);
        fprintf(stderr, "INTERCEPT: vkGetPhysicalDeviceFeatures2 RETURNED\n");
    } else {
        fprintf(stderr, "INTERCEPT: could not find real vkGetPhysicalDeviceFeatures2!\n");
    }
}

/* Also intercept the KHR version */
void vkGetPhysicalDeviceFeatures2KHR(VkPhysicalDevice pdev, VkPhysicalDeviceFeatures2* pFeatures) {
    vkGetPhysicalDeviceFeatures2(pdev, pFeatures);
}
