// SPDX-License-Identifier: MIT

//! UTF-8 validation for complete and fragmented input.
//!
//! Use `validate` for complete byte sequences and `Validator`
//! for incremental validation across multiple chunks.
//!
//! Custom sources allow validation to be combined with
//! other operations, such as WebSocket unmasking.
//!
//! SIMD acceleration is selected at compile time according
//! to the compilation target and its enabled CPU features.
//!
//! No heap allocation is required.

const utf8 = @import("utf8.zig");

/// SIMD primitives and backend information.
pub const simd = @import("simd.zig");

/// Errors returned by UTF-8 validation.
pub const UTF8Error = utf8.UTF8Error;

/// Incremental UTF-8 validator.
pub const Validator = utf8.Validator;

/// Validates a complete byte sequence.
pub const validate = utf8.validate;

/// Validates a complete sequence from a custom source.
pub const validateSource = utf8.validateSource;

/// Determines the available backend for a target CPU.
pub const forCpu = simd.forCpu;

/// Resolves a build target and reports unsupported architectures.
pub const resolveTarget = simd.resolveTarget;
