#define _GNU_SOURCE
#include <stdio.h>
#include <dlfcn.h>
#include <vulkan/vulkan.h>
#include <signal.h>
#include <unistd.h>

/* Intercept ALL interesting Vulkan calls to trace what happens */

typedef VkResult (*PFN_vkCreateInstance_t)(const VkInstanceCreateInfo*, const VkAllocationCallbacks*, VkInstance*);
typedef VkResult (*PFN_vkEnumeratePhysicalDevices_t)(VkInstance, uint32_t*, VkPhysicalDevice*);
typedef VkResult (*PFN_vkEnumerateDeviceExtensionProperties_t)(VkPhysicalDevice, const char*, uint32_t*, VkExtensionProperties*);
typedef void (*PFN_vkGetPhysicalDeviceFeatures2_t)(VkPhysicalDevice, VkPhysicalDeviceFeatures2*);
typedef void (*PFN_vkGetPhysicalDeviceProperties_t)(VkPhysicalDevice, VkPhysicalDeviceProperties*);
typedef void (*PFN_vkGetPhysicalDeviceProperties2_t)(VkPhysicalDevice, VkPhysicalDeviceProperties2*);
typedef void (*PFN_vkGetPhysicalDeviceMemoryProperties_t)(VkPhysicalDevice, VkPhysicalDeviceMemoryProperties*);

VkResult vkCreateInstance(const VkInstanceCreateInfo* pCreateInfo, const VkAllocationCallbacks* pAllocator, VkInstance* pInstance) {
    fprintf(stderr, "TRACE: vkCreateInstance(enabledExtCount=%d)\n", pCreateInfo->enabledExtensionCount);
    for (uint32_t i = 0; i < pCreateInfo->enabledExtensionCount; i++)
        fprintf(stderr, "  ext: %s\n", pCreateInfo->ppEnabledExtensionNames[i]);
    fflush(stderr);
    PFN_vkCreateInstance_t real = (PFN_vkCreateInstance_t)dlsym(RTLD_NEXT, "vkCreateInstance");
    VkResult r = real(pCreateInfo, pAllocator, pInstance);
    fprintf(stderr, "TRACE: vkCreateInstance returned %d\n", r); fflush(stderr);
    return r;
}

VkResult vkEnumeratePhysicalDevices(VkInstance inst, uint32_t *pCount, VkPhysicalDevice *pDevs) {
    fprintf(stderr, "TRACE: vkEnumeratePhysicalDevices(pCount=%d, pDevs=%p)\n", *pCount, (void*)pDevs);
    fflush(stderr);
    PFN_vkEnumeratePhysicalDevices_t real = (PFN_vkEnumeratePhysicalDevices_t)dlsym(RTLD_NEXT, "vkEnumeratePhysicalDevices");
    VkResult r = real(inst, pCount, pDevs);
    fprintf(stderr, "TRACE: vkEnumeratePhysicalDevices returned %d, count=%d\n", r, *pCount); fflush(stderr);
    return r;
}

VkResult vkEnumerateDeviceExtensionProperties(VkPhysicalDevice pdev, const char *layer, uint32_t *pCount, VkExtensionProperties *pProps) {
    fprintf(stderr, "TRACE: vkEnumerateDeviceExtensionProperties(count=%d, props=%p)\n", *pCount, (void*)pProps);
    fflush(stderr);
    PFN_vkEnumerateDeviceExtensionProperties_t real = (PFN_vkEnumerateDeviceExtensionProperties_t)dlsym(RTLD_NEXT, "vkEnumerateDeviceExtensionProperties");
    VkResult r = real(pdev, layer, pCount, pProps);
    fprintf(stderr, "TRACE: vkEnumerateDeviceExtensionProperties returned %d, count=%d\n", r, *pCount); fflush(stderr);
    return r;
}

void vkGetPhysicalDeviceProperties(VkPhysicalDevice pdev, VkPhysicalDeviceProperties *pProps) {
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceProperties\n"); fflush(stderr);
    PFN_vkGetPhysicalDeviceProperties_t real = (PFN_vkGetPhysicalDeviceProperties_t)dlsym(RTLD_NEXT, "vkGetPhysicalDeviceProperties");
    real(pdev, pProps);
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceProperties done, name=%s api=%d.%d.%d\n",
        pProps->deviceName,
        VK_VERSION_MAJOR(pProps->apiVersion),
        VK_VERSION_MINOR(pProps->apiVersion),
        VK_VERSION_PATCH(pProps->apiVersion));
    fflush(stderr);
}

void vkGetPhysicalDeviceMemoryProperties(VkPhysicalDevice pdev, VkPhysicalDeviceMemoryProperties *pProps) {
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceMemoryProperties\n"); fflush(stderr);
    PFN_vkGetPhysicalDeviceMemoryProperties_t real = (PFN_vkGetPhysicalDeviceMemoryProperties_t)dlsym(RTLD_NEXT, "vkGetPhysicalDeviceMemoryProperties");
    real(pdev, pProps);
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceMemoryProperties done, types=%d heaps=%d\n",
        pProps->memoryTypeCount, pProps->memoryHeapCount);
    fflush(stderr);
}

void vkGetPhysicalDeviceFeatures2(VkPhysicalDevice pdev, VkPhysicalDeviceFeatures2* pFeatures) {
    int count = 0;
    VkBaseOutStructure *s = (VkBaseOutStructure*)pFeatures->pNext;
    while (s) { count++; s = s->pNext; }
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceFeatures2 (%d pNext structs)\n", count);
    fflush(stderr);

    /* Set alarm to detect hang */
    alarm(3);

    PFN_vkGetPhysicalDeviceFeatures2_t real = (PFN_vkGetPhysicalDeviceFeatures2_t)dlsym(RTLD_NEXT, "vkGetPhysicalDeviceFeatures2");
    if (!real) {
        fprintf(stderr, "TRACE: ERROR - dlsym failed for vkGetPhysicalDeviceFeatures2\n"); fflush(stderr);
        return;
    }
    real(pdev, pFeatures);
    alarm(0);
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceFeatures2 done\n"); fflush(stderr);
}

void vkGetPhysicalDeviceFeatures2KHR(VkPhysicalDevice pdev, VkPhysicalDeviceFeatures2* pFeatures) {
    vkGetPhysicalDeviceFeatures2(pdev, pFeatures);
}

void vkGetPhysicalDeviceProperties2(VkPhysicalDevice pdev, VkPhysicalDeviceProperties2* pProps) {
    int count = 0;
    VkBaseOutStructure *s = (VkBaseOutStructure*)pProps->pNext;
    while (s) { count++; s = s->pNext; }
    fprintf(stderr, "TRACE: vkGetPhysicalDeviceProperties2 (%d pNext structs)\n", count);
    fflush(stderr);
    PFN_vkGetPhysicalDeviceProperties2_t real = (PFN_vkGetPhysicalDeviceProperties2_t)dlsym(RTLD_NEXT, "vkGetPhysicalDeviceProperties2");
    if (real) {
        real(pdev, pProps);
        fprintf(stderr, "TRACE: vkGetPhysicalDeviceProperties2 done\n"); fflush(stderr);
    }
}

void vkGetPhysicalDeviceProperties2KHR(VkPhysicalDevice pdev, VkPhysicalDeviceProperties2* pProps) {
    vkGetPhysicalDeviceProperties2(pdev, pProps);
}
