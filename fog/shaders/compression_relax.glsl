#[compute]
#version 450
#include "fluid_common.glslinc"
layout(local_size_x=8,local_size_y=8,local_size_z=1) in;

layout(set=0,binding=3) uniform sampler2D previous_state;
layout(set=0,binding=4) uniform sampler2D previous_coordinates;
layout(r32f,set=0,binding=5) uniform writeonly image2D next_state;
layout(rgba32f,set=0,binding=6) uniform writeonly image2D next_coordinates;
layout(rgba16f,set=0,binding=7) uniform image2D display_state;
layout(push_constant,std430) uniform Relaxation {
    ivec2 origin;
    ivec2 extent;
    vec2 fraction;
    float dt;
    float publish;
} relaxation;

const float COMPRESSION_THRESHOLD=1.15;
const ivec2 OFFSETS[4]=ivec2[](ivec2(1,0),ivec2(-1,0),ivec2(0,1),ivec2(0,-1));

void main() {
    ivec2 local_id=ivec2(gl_GlobalInvocationID.xy);
    if(any(greaterThanEqual(local_id,relaxation.extent))) { return; }
    ivec2 id=local_id+relaxation.origin;
    vec2 cell=params.region.xy/vec2(imageSize(next_state));
    float density=texelFetch(previous_state,id,0).r;
    vec4 coordinates=texelFetch(previous_coordinates,id,0);
    float change=0.0;
    vec4 incoming=vec4(0.0);
    vec2 drift=vec2(0.0);

    if(texelFetch(obstacle_map,id,0).r>0.0) {
        float pressure=max(density-COMPRESSION_THRESHOLD,0.0);
        for(int i=0;i<4;++i) {
            ivec2 offset=OFFSETS[i], adjacent=local_id+offset;
            if(any(lessThan(adjacent,ivec2(0))) || any(greaterThanEqual(adjacent,relaxation.extent))) { continue; }
            ivec2 neighbor=id+offset;
            if(texelFetch(obstacle_map,neighbor,0).r<=0.0) { continue; }
            float other=texelFetch(previous_state,neighbor,0).r;
            float other_pressure=max(other-COMPRESSION_THRESHOLD,0.0);
            // Both cells use the same face coefficient and opposite pressure differences.
            float amount=(pressure-other_pressure)*(offset.x==0 ? relaxation.fraction.y : relaxation.fraction.x);
            change-=amount;
            if(amount<0.0) {
                incoming-=amount*(texelFetch(previous_coordinates,neighbor,0)-coordinates);
            }
            if(relaxation.publish>0.5 && amount!=0.0) {
                float donor=amount>0.0 ? density : other;
                float distance=offset.x==0 ? cell.y : cell.x;
                drift+=vec2(offset)*amount*distance/(2.0*relaxation.dt*donor);
            }
        }
    }
    density+=change;
    if(density>0.000001) { coordinates+=incoming/density; }
    imageStore(next_state,id,vec4(density));
    imageStore(next_coordinates,id,coordinates);
    if(relaxation.publish>0.5) {
        vec4 state=imageLoad(display_state,id);
        state.r=density;
        state.gb+=drift;
        imageStore(display_state,id,state);
    }
}
