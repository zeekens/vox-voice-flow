// Compiled once by the Metal driver. Keeping the MSL here also lets the standalone
// SwiftPM executable run without a resource bundle or the optional Metal toolchain.
enum StormShader {
    static let source = #"""
        #include <metal_stdlib>
        using namespace metal;

        struct Frame {
            float4 screen;   // width, height in points, time, microphone power
            float4 border;   // inset, radius, thickness, intensity
            float4 badge;    // half width, center y, half height, orbit in turns
            float4 state;    // processing, success, error, initial charge
        };

        // Four nonoverlapping strips leave the center of the desktop untouched.
        vertex float4 stormVertex(uint vid [[vertex_id]], uint strip [[instance_id]],
                                  constant Frame &f [[buffer(0)]]) {
            float2 size = f.screen.xy;
            float reach = f.border.x + max(86.0f * f.border.z, 0.35f * f.border.y + 44.0f);
            float2 guardBand = min(float2(reach), size * 0.5f);
            float top = min(size.y - guardBand.y, max(guardBand.y, f.badge.y + f.badge.z + reach));
            float bottom = size.y - guardBand.y;
            float4 rect;
            switch (strip) {
                case 0: rect = float4(0, 0, size.x, top); break;
                case 1: rect = float4(0, bottom, size.x, size.y); break;
                case 2: rect = float4(0, top, guardBand.x, bottom); break;
                default: rect = float4(size.x-guardBand.x, top, size.x, bottom); break;
            }
            float2 corner = float2(vid & 1u, vid >> 1u);
            float2 p = mix(rect.xy, rect.zw, corner);
            return float4(p / size * float2(2,-2) + float2(-1,1), 0, 1);
        }

        // Value noise with a time-dependent, continuous phase at each lattice point.
        // The finer detail moves faster than the trunk, like an electric discharge.
        float field(float2 p, float t) {
            float2 cell = floor(p);
            float2 u = fract(p);
            float4 h = dot(cell, float2(1, 157)) + float4(0, 1, 157, 158);
            float4 a = fract(h * 0.1031f);
            a *= a + 33.33f;
            a = fract(a * (a + a));
            float4 v = abs(fract(a + t * (0.17f + 0.08f * a)) - 0.5f) * 4 - 1;
            u = mix(u, u*u*(3-2*u), 0.32f);
            return mix(mix(v.x,v.y,u.x), mix(v.z,v.w,u.x), u.y);
        }

        float2 spin(float2 p) { return float2(1.73f*p.x - 1.21f*p.y, 1.21f*p.x + 1.73f*p.y); }
        float spark(float2 p, float t, bool fine) {
            float s = field(p, t);
            p = spin(p);
            s += 0.58f * field(p, t*1.36f);
            p = spin(p);
            s += 0.32f * field(p, t*1.92f);
            p = spin(p);
            s += 0.185f * field(p, t*2.35f);
            if (fine) s += 0.094f * field(spin(p), t*2.92f);
            return s;
        }

        // Fine white channel, saturated sheath and broad corona. Smooth the core
        // by its screen-space slope so diagonal forks survive Retina downsampling.
        float3 arc(float signedDistance, float width, float power, float aa) {
            float dist = abs(signedDistance);
            float core = 1 - smoothstep(max(0.0f, width-aa), width+aa, dist);
            return power * float3(core, exp2(-dist / (width*3)), exp2(-dist / (width*12)));
        }

        float3 arc(float signedDistance, float width, float power) {
            return arc(signedDistance, width, power, clamp(fwidth(signedDistance)*0.48f, 0.23f, 2.0f));
        }

        fragment half4 stormFragment(float4 position [[position]],
                                     constant Frame &f [[buffer(0)]],
                                     constant float2 &pixelSize [[buffer(1)]]) {
            float2 p = position.xy * pixelSize;
            float2 halfScreen = 0.5f * f.screen.xy;
            float2 centered = p - halfScreen;
            float t = f.screen.z;
            float voice = saturate(f.screen.w);
            float scale = f.border.z;
            float level = f.border.w;
            float radius = f.border.y;
            float2 box = abs(centered) - halfScreen + f.border.x + radius;
            float rim = radius - length(max(box, 0.0f)) - min(0.0f, max(box.x, box.y));

            // Bend the discharge around the status pill. The unbroken upper strand
            // and the backlit pocket beneath it share the same screen coordinates.
            float x = abs(centered.x);
            float wing = 120 + 18*voice;
            float pocket = (1-smoothstep(f.badge.x-25, f.badge.x+wing, x))
                           * (1-smoothstep(halfScreen.y*0.68f, halfScreen.y, p.y));
            float depth = f.badge.y + f.badge.z + 7 - f.border.x;
            float d = rim - pocket*depth;
            if (d > 83*scale || rim < -56*scale) return half4(0);

            float processing = f.state.x, success = f.state.y, error = f.state.z;
            float listening = saturate(1 - processing - success - error);
            float voiceDrive = mix(voice, sqrt(voice), 0.55f);
            float voicePower = mix(1.0f, 0.36f + 1.18f*voiceDrive, listening);
            float secondaryGate = mix(1.0f, 0.24f + 0.92f*smoothstep(0.04f, 0.48f, voice), listening);
            float forkVoiceGate = mix(1.0f, 0.12f + 1.13f*smoothstep(0.10f, 0.68f, voice), listening);
            float ambientFloor = mix(1.0f, 0.34f + 0.90f*voiceDrive, listening);
            float phase = f.badge.w * 6.2831853f;
            float2 direction = normalize(centered/halfScreen);
            float sweep = dot(direction, float2(sin(phase), -cos(phase)));
            float2 orbit = saturate(0.5f + float2(0.5f,-0.5f)*sweep);
            float2 squared = orbit*orbit;
            float2 fourth = squared*squared;
            float2 eighth = fourth*fourth;
            float head = eighth.x*fourth.x*squared.x;
            float tail = eighth.y;
            float2 q = p + float2(22,-12)*t;
            float slow = field(q/162, t*0.7f);
            float flare = smoothstep(0.02f,0.82f,field(p/114 + 23, t*1.55f));
            float forkGate = smoothstep(-0.45f,0.46f,field(p/126 - 51, t*1.74f));
            float force = 0.79f + 0.45f*voice + 0.46f*flare + 0.62f*head + 0.34f*tail;
            float baseEnergy = level * force * (1 - 0.19f*success);
            float energy = baseEnergy*voicePower;
            float drift = (1 - 0.52f*processing - 0.61f*success) * mix(1.0f, 0.50f + 1.05f*voice, listening);
            float2 warp = float2(slow,field(q/90-8.3f,t))*11;
            float2 a = (p+warp)/54;
            float2 b = (p-warp)/42 + 37;
            float strand = spark(a,t*1.13f,true);
            float guest = spark(b,t*1.39f,false);
            // Bend strong outward kinks back toward the glass at small insets.
            // Leave inward forks and the arc under the status pill unconstrained.
            float2 delta = float2(13.5f*strand,17.0f*guest)*scale*drift;
            float2 room = f.border.x + float2(5,9)*scale + pocket*depth - 1.5f;
            delta = max(delta,0.0f) - room*tanh(max(-delta,0.0f)/room);
            float arcA = d - 5*scale - delta.x;
            float arcB = d - 9*scale - delta.y;
            float width = scale*(mix(0.78f, 0.44f, listening)
                + 0.33f*head*mix(1.0f, 0.55f + 0.45f*voiceDrive, listening) + 0.76f*voiceDrive*listening);
            float3 main = arc(arcA,width,energy*(0.84f+0.20f*slow+0.28f*head));
            float3 second = arc(arcB,width*0.62f,energy*secondaryGate*(0.16f+0.78f*forkGate));

            // Split at nodes on the trunk and taper the free ends into the desktop.
            float split = field((p-warp)/69+17,t*1.26f);
            float distanceFromNode = abs(split);
            float branch = arcA - scale*(34*distanceFromNode + 5*guest)*drift;
            float branchPower = (1-smoothstep(0.14f,0.89f,distanceFromNode)) * (0.15f+0.85f*flare)*forkVoiceGate;
            float3 tips = arc(branch,width*0.51f,energy*branchPower);
            // Skip faint twigs. A fixed AA width avoids derivatives in divergent lanes.
            if (branchPower*forkGate > 0.015f) {
                float twig = branch - scale*16*field(p/28+31,t*2)*drift;
                tips += arc(twig,width*0.34f,energy*branchPower*forkGate*0.67f,0.55f);
            }
            float3 arch = arc(rim - scale*(3+6*guest),width*0.73f,energy*pocket*0.92f);
            float3 line = main+second+tips+arch;

            float3 cyan = float3(0.018f,0.59f,1.0f);
            float3 violet = float3(0.52f,0.055f,1.0f);
            cyan = mix(cyan,float3(0.018f,0.89f,1.0f),processing);
            violet = mix(violet,float3(0.86f,0.12f,1.0f),processing);
            cyan = mix(cyan,float3(0.02f,0.99f,0.60f),success);
            violet = mix(violet,float3(0.01f,0.54f,0.94f),success);
            cyan = mix(cyan,float3(1,0.33f,0.02f),error);
            violet = mix(violet,float3(1,0.01f,0.27f),error);
            float hue = smoothstep(-0.7f,0.7f,sweep + 0.65f*slow - 0.18f);
            float3 primary = mix(violet,cyan,hue);
            float3 secondary = mix(cyan,violet,hue);
            float haze = exp2(-abs(d-4*scale)/(15*scale))*(0.35f+0.14f*slow+0.13f*flare);
            float cloud = pocket * (1-smoothstep(-10.0f,24.0f,d+8*guest)) * (0.62f+0.14f*slow);
            float halo = (haze+cloud*0.45f)*baseEnergy*ambientFloor;
            float3 tintA = primary*(main.y*1.22f+main.z*0.46f+halo);
            float3 tintB = secondary*((second.y+tips.y+arch.y)*1.12f + (second.z+tips.z+arch.z)*0.39f);
            float3 color = tintA+tintB + float3(0.93f,0.95f,1)*line.x*1.24f;
            float cloudLevel = level*mix(1.0f, 0.45f + 0.70f*voiceDrive, listening);
            float alpha = saturate(halo+cloud*cloudLevel + dot(line,float3(0.84f,1.04f,0.53f)));
            // Dark backing makes the ionized center readable on a white desktop.
            float density = (1-smoothstep(39*scale,80*scale,d)) * smoothstep(-55*scale,-17*scale,rim);
            float edge = min(1.0f, f.state.w) * density;
            return half4(half3(min(color,float3(alpha))*edge),half(alpha*edge));
        }
        """#
}
