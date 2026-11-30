"""AiNanBan telephone gateway.

An isolated service that answers a telephone provider's webhooks and real-time conversation
connection on behalf of one AiNanBan customer. It is never part of the iPhone app and holds the
provider credentials the app must not have. Nothing here has been connected to a live provider.

See docs/telephony.md, docs/api/README.md and telephony/gateway/README.md.
"""

#: The version of the HTTP contract this code implements (docs/api/openapi.json `info.version`).
API_VERSION = "0.2.0"

import logging as _logging

# A library logs through the application's configuration and says nothing by itself.
_logging.getLogger("ainanban.gateway").addHandler(_logging.NullHandler())
