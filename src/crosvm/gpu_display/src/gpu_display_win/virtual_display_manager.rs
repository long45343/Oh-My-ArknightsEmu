// Copyright 2023 The ChromiumOS Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

use euclid::rect;
use euclid::Box2D;
use euclid::Size2D;
use euclid::Transform2D;

use super::math_util::SizeExtension;
use super::HostWindowSpace;
use super::VirtualDisplaySpace;

type HostWindowSize = Size2D<i32, HostWindowSpace>;
type VirtualDisplaySize = Size2D<i32, VirtualDisplaySpace>;
type HostToGuestTransform = Transform2D<f64, HostWindowSpace, VirtualDisplaySpace>;

/// 取整误差的容差：两者相差不超过这么多像素时直接铺满，不留可见黑边。
///
/// 窗口边框、DPI 缩放、`WM_SIZE` 与客户区的取整都会带来 1~3 px 的系统性偏差；
/// 在这么小的范围内宁可轻微拉伸 1 px，也不要露出一条细黑边。
const LETTERBOX_TOLERANCE_PX: i32 = 4;

/// This struct is managing the host window to guest display coordinates transform.
///
/// 本地修改：guest 分辨率在启动时固定（不再运行期改），所以这里必须真正做等比缩放：
/// 宿主窗口和 guest 宽高比不一致时，画面按最大内接矩形居中显示（letterbox），
/// 同时把鼠标坐标从宿主窗口映射回 guest 坐标。
pub struct NoopVirtualDisplayManager {
    host_to_guest_transform: HostToGuestTransform,
    host_viewport_size: HostWindowSize,
    virtual_display_size: VirtualDisplaySize,
}

impl NoopVirtualDisplayManager {
    pub fn new(
        host_viewport_size: &HostWindowSize,
        virtual_display_size: &VirtualDisplaySize,
    ) -> Self {
        let mut manager = Self {
            host_to_guest_transform: Default::default(),
            host_viewport_size: *host_viewport_size,
            virtual_display_size: *virtual_display_size,
        };
        manager.update_host_guest_transforms(host_viewport_size);
        manager
    }

    /// Returns the rectangle to show the virtual display in the host window coordinate.
    ///
    /// 宽高比一致（含取整误差）时铺满整个窗口，否则按最大内接矩形居中。
    pub fn get_virtual_display_projection_box(&self) -> Box2D<i32, HostWindowSpace> {
        let host = self.host_viewport_size;
        if host.width <= 0 || host.height <= 0 {
            return rect(0, 0, 0, 0).to_box2d();
        }
        if self.virtual_display_size.width <= 0 || self.virtual_display_size.height <= 0 {
            return rect(0, 0, host.width, host.height).to_box2d();
        }

        let expected_aspect_ratio =
            self.virtual_display_size.width as f32 / self.virtual_display_size.height as f32;
        let inner = HostWindowSize::get_largest_inner_rect_size(&host, expected_aspect_ratio);

        // 边框、DPI 取整会让内接框比窗口差一两个像素；这种差距看不出来，
        // 直接铺满，避免边缘出现一条细黑线。
        let (width, height) = if (host.width - inner.width).abs() <= LETTERBOX_TOLERANCE_PX
            && (host.height - inner.height).abs() <= LETTERBOX_TOLERANCE_PX
        {
            (host.width, host.height)
        } else {
            (inner.width, inner.height)
        };

        let x = (host.width - width) / 2;
        let y = (host.height - height) / 2;
        rect(x, y, width, height).to_box2d()
    }

    pub fn update_host_guest_transforms(&mut self, host_viewport_size: &HostWindowSize) {
        self.host_viewport_size = *host_viewport_size;

        // 最小化时窗口是 0x0，跳过更新，保留上一次有效的变换。
        let box_rect = self.get_virtual_display_projection_box();
        let box_width = box_rect.width() as f64;
        let box_height = box_rect.height() as f64;
        if box_width <= 0.0 || box_height <= 0.0 {
            return;
        }

        let scale_x = self.virtual_display_size.width as f64 / box_width;
        let scale_y = self.virtual_display_size.height as f64 / box_height;

        // 先平移到投影框左上角，再缩放到 guest 分辨率。
        self.host_to_guest_transform =
            Transform2D::translation(-(box_rect.min.x as f64), -(box_rect.min.y as f64))
                .then_scale(scale_x, scale_y);
    }

    pub fn get_host_to_guest_transform(&self) -> &HostToGuestTransform {
        &self.host_to_guest_transform
    }

    /// guest 分辨率（启动时固定），用于窗口锁比例。
    pub fn get_virtual_display_size(&self) -> VirtualDisplaySize {
        self.virtual_display_size
    }
}
