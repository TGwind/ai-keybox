#!/bin/sh
# SPDX-FileCopyrightText: 2026 TGwind
# SPDX-License-Identifier: MIT
# 只在 key connect 用密码登录时由 ssh 调用，密码来自当次的环境变量
printf '%s\n' "$SSH_PASSWORD"
