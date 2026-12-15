// The XP / VX script compiler's output (xp_tools_post.js): each line its programs print goes to the compile's sink.
Module['print'] = (s) => (Module['xpToolsSink'] ? Module['xpToolsSink'].out.push(s) : console.log(s));
Module['printErr'] = (s) => (Module['xpToolsSink'] ? Module['xpToolsSink'].err.push(s) : console.error(s));
