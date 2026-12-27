/*
 * mach_vm_region on every Apple platform.
 *
 * macOS has <mach/mach_vm.h>. The iOS SDK ships that header as "unsupported"
 * (an #error), but the same kernel call is there as vm_region_64, whose
 * address and size are vm_address_t / vm_size_t: 64-bit on arm64 like the
 * mach_vm_ types, but distinct C types, so it is wrapped rather than renamed.
 */
#ifndef PS3EMU_APPLE_MACH_VM_H
#define PS3EMU_APPLE_MACH_VM_H

#include <TargetConditionals.h>
#include <mach/mach.h>

#if TARGET_OS_IPHONE
static inline kern_return_t ps3emu_mach_vm_region(vm_map_t task, mach_vm_address_t* address,
                                                  mach_vm_size_t* size, vm_region_flavor_t flavor,
                                                  vm_region_info_t info,
                                                  mach_msg_type_number_t* count,
                                                  mach_port_t* object_name)
{
    vm_address_t a = (vm_address_t)*address;
    vm_size_t    s = 0;
    const kern_return_t kr = vm_region_64(task, &a, &s, flavor, info, count, object_name);
    *address = (mach_vm_address_t)a;
    *size    = (mach_vm_size_t)s;
    return kr;
}
#  define mach_vm_region ps3emu_mach_vm_region
#else
#  include <mach/mach_vm.h>
#endif

#endif /* PS3EMU_APPLE_MACH_VM_H */
