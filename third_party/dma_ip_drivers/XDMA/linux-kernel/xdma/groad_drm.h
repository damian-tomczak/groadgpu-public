/* SPDX-License-Identifier: GPL-2.0 */
#ifndef __GROAD_DRM_KMD_H__
#define __GROAD_DRM_KMD_H__

#include <linux/types.h>

struct xdma_pci_dev;
struct groad_drm_device;

int groad_drm_register(struct xdma_pci_dev *xpdev);
void groad_drm_quiesce(struct groad_drm_device *gdev);
void groad_drm_resume(struct groad_drm_device *gdev);
int groad_drm_pm_suspend(struct groad_drm_device *gdev);
int groad_drm_pm_resume(struct groad_drm_device *gdev);
void groad_drm_pm_fail(struct groad_drm_device *gdev);
bool groad_drm_has_quarantine(struct groad_drm_device *gdev);
void groad_drm_unregister(struct groad_drm_device *gdev);

#endif
