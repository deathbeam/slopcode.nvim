# SPDX-License-Identifier: MIT


class LiteLLM_Params:
    def __init__(self, model="", extra_headers=None, **kwargs):
        self.model = model
        self.extra_headers = extra_headers
