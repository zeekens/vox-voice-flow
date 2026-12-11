#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 u_screen; // logical width, height, time, microphone power
    vec4 u_border; // inset, radius, thickness, intensity
    vec4 u_badge;  // half width, center y, half height, orbit in turns
    vec4 u_state;  // processing, success, error, initial charge
};

float unitRange(float x) { return clamp(x, 0.0, 1.0); }

// Value noise with a time-dependent, continuous phase at each lattice point.
// The finer detail moves faster than the trunk, like an electric discharge.
float field(vec2 p, float t) {
    vec2 cell = floor(p);
    vec2 u = fract(p);
    vec4 h = dot(cell, vec2(1, 157)) + vec4(0, 1, 157, 158);
    vec4 a = fract(h * 0.1031);
    a *= a + 33.33;
    a = fract(a * (a + a));
    vec4 v = abs(fract(a + t * (0.17 + 0.08 * a)) - 0.5) * 4 - 1;
    u = mix(u, u*u*(3-2*u), 0.32);
    return mix(mix(v.x,v.y,u.x), mix(v.z,v.w,u.x), u.y);
}

vec2 spin(vec2 p) { return vec2(1.73*p.x - 1.21*p.y, 1.21*p.x + 1.73*p.y); }
float spark(vec2 p, float t) {
    float s = field(p, t);
    p = spin(p);
    s += 0.58 * field(p, t*1.36);
    p = spin(p);
    s += 0.32 * field(p, t*1.92);
    p = spin(p);
    s += 0.185 * field(p, t*2.35);
    p = spin(p);
    s += 0.094 * field(p, t*2.92);
    return s;
}

// Fine white channel, saturated sheath and broad corona. Smooth the core
// by its screen-space slope so diagonal forks survive high-DPI scaling.
vec3 arc(float signedDistance, float width, float power) {
    float dist = abs(signedDistance);
    float aa = clamp(fwidth(signedDistance)*0.48, 0.23, 2.0);
    float core = 1 - smoothstep(max(0.0, width-aa), width+aa, dist);
    return power * vec3(core, exp2(-dist / (width*3)), exp2(-dist / (width*12)));
}

void main() {
    vec2 p = qt_TexCoord0 * u_screen.xy;
    vec2 halfScreen = 0.5 * u_screen.xy;
    vec2 centered = p - halfScreen;
    float t = u_screen.z;
    float voice = u_screen.w;
    float scale = u_border.z;
    float level = u_border.w;
    float radius = u_border.y;
    vec2 box = abs(centered) - halfScreen + u_border.x + radius;
    float rim = radius - length(max(box, 0.0)) - min(0.0, max(box.x, box.y));

    // Bend the discharge around the status pill. The unbroken upper strand
    // and the backlit pocket beneath it share the same screen coordinates.
    float x = abs(centered.x);
    float wing = 120 + 18*voice;
    float pocket = (1-smoothstep(u_badge.x-25, u_badge.x+wing, x))
                   * (1-smoothstep(halfScreen.y*0.68, halfScreen.y, p.y));
    float depth = u_badge.y + u_badge.z + 7 - u_border.x;
    float d = rim - pocket*depth;
    // Skip all noise and arc work for the transparent desktop interior.
    if (d > 83*scale || rim < -56*scale) {
        fragColor = vec4(0.0);
        return;
    }

    float processing = u_state.x, success = u_state.y, error = u_state.z;
    float phase = u_badge.w * 6.2831853;
    vec2 direction = normalize(centered/halfScreen + vec2(0.000001));
    float sweep = dot(direction, vec2(sin(phase), -cos(phase)));
    float head = pow(unitRange(0.5 + 0.5*sweep), 14.0);
    float tail = pow(unitRange(0.5 - 0.5*sweep), 8.0);
    vec2 q = p + vec2(22,-12)*t;
    float slow = field(q/162, t*0.7);
    float flare = smoothstep(0.02,0.82,field(p/114 + 23, t*1.55));
    float forkGate = smoothstep(-0.45,0.46,field(p/126 - 51, t*1.74));
    float force = 0.79 + 0.45*voice + 0.46*flare + 0.62*head + 0.34*tail;
    float energy = level * force * (1 - 0.19*success);
    float drift = (1 - 0.52*processing - 0.61*success) * (1+0.38*voice);
    vec2 warp = vec2(slow,field(q/90-8.3,t))*11;
    vec2 a = (p+warp)/54;
    vec2 b = (p-warp)/42 + 37;
    float strand = spark(a,t*1.13);
    float guest = spark(b,t*1.39);
    // Bend strong outward kinks back toward the glass at small insets.
    // Leave inward forks and the arc under the status pill unconstrained.
    vec2 delta = vec2(13.5*strand,17.0*guest)*scale*drift;
    vec2 room = u_border.x + vec2(5,9)*scale + pocket*depth - 1.5;
    // Positive tanh expressed with exp for older GLSL targets of qsb.
    vec2 attenuation = exp(-2.0 * max(-delta, 0.0) / room);
    delta = max(delta, 0.0) - room * (1.0 - attenuation) / (1.0 + attenuation);
    float arcA = d - 5*scale - delta.x;
    float arcB = d - 9*scale - delta.y;
    float width = scale*(0.78 + 0.33*head + 0.28*voice);
    vec3 trunk = arc(arcA,width,energy*(0.84+0.20*slow+0.28*head));
    vec3 second = arc(arcB,width*0.62,energy*(0.16+0.78*forkGate));

    // Split at nodes on the trunk and taper the free ends into the desktop.
    float split = field((p-warp)/69+17,t*1.26);
    float distanceFromNode = abs(split);
    float branch = arcA - scale*(34*distanceFromNode + 5*guest)*drift;
    float branchPower = (1-smoothstep(0.14,0.89,distanceFromNode)) * (0.15+0.85*flare);
    vec3 tips = arc(branch,width*0.51,energy*branchPower);
    float twig = branch - scale*16*field(p/28+31,t*2)*drift;
    tips += arc(twig,width*0.34,energy*branchPower*forkGate*0.67);
    vec3 arch = arc(rim - scale*(3+6*guest),width*0.73,energy*pocket*0.92);
    vec3 channels = trunk+second+tips+arch;

    vec3 cyan = vec3(0.018,0.59,1.0);
    vec3 violet = vec3(0.52,0.055,1.0);
    cyan = mix(cyan,vec3(0.018,0.89,1.0),processing);
    violet = mix(violet,vec3(0.86,0.12,1.0),processing);
    cyan = mix(cyan,vec3(0.02,0.99,0.60),success);
    violet = mix(violet,vec3(0.01,0.54,0.94),success);
    cyan = mix(cyan,vec3(1,0.33,0.02),error);
    violet = mix(violet,vec3(1,0.01,0.27),error);
    float hue = smoothstep(-0.7,0.7,sweep + 0.65*slow - 0.18);
    vec3 primary = mix(violet,cyan,hue);
    vec3 secondary = mix(cyan,violet,hue);
    float haze = exp2(-abs(d-4*scale)/(15*scale))*(0.35+0.14*slow+0.13*flare);
    float cloud = pocket * (1-smoothstep(-10.0,24.0,d+8*guest)) * (0.62+0.14*slow);
    float halo = (haze+cloud*0.45)*energy;
    vec3 tintA = primary*(trunk.y*1.22+trunk.z*0.46+halo);
    vec3 tintB = secondary*((second.y+tips.y+arch.y)*1.12 + (second.z+tips.z+arch.z)*0.39);
    vec3 color = tintA+tintB + vec3(0.93,0.95,1)*channels.x*1.24;
    float alpha = unitRange(halo+cloud*level + dot(channels,vec3(0.84,1.04,0.53)));
    // Dark backing makes the ionized center readable on a white desktop.
    float density = (1-smoothstep(39*scale,80*scale,d)) * smoothstep(-55*scale,-17*scale,rim);
    float edge = min(1.0, u_state.w) * density;
    fragColor = vec4(min(color, vec3(alpha)), alpha) * (edge * qt_Opacity);
}
